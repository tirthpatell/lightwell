import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// High-performance UIKit `UICollectionView` timeline grid driven by Immich bucket counts:
/// - Exact scroll height from frame 1 (even before buckets download)
/// - Pinch-to-zoom column density steps (compact width: 3/5/7, regular width: 5/7/9)
/// - Right-edge scrubber handle with Month/Year label and year-boundary haptics
/// - ImageIO prefetching + ThumbHash-only fast-scrubbing mode
struct TimelineCollectionView: UIViewControllerRepresentable {
    let model: TimelineModel
    let accountID: UUID
    let client: ImmichClient
    let imagePipeline: ImagePipeline
    let revision: Int
    let loadCount: Int
    let isSelecting: Bool
    let selectedIDs: Set<String>
    let onSelectItem: (String, Int) -> Void
    let onToggleSelection: (TimelineItem) -> Void
    let menuActions: (TimelineItem) -> [TimelineMenuAction]
    let onRefresh: () async -> Void

    func makeUIViewController(context: Context) -> TimelineCollectionViewController {
        TimelineCollectionViewController(content: self)
    }

    func updateUIViewController(_ uiViewController: TimelineCollectionViewController, context: Context) {
        uiViewController.update(self)
    }
}

@MainActor
final class TimelineCollectionViewController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching,
    UIGestureRecognizerDelegate
{
    private var content: TimelineCollectionView
    private var model: TimelineModel { content.model }

    private var lastRevision: Int = -1
    private var lastLoadCount: Int = 0
    /// What the grid currently shows. The model can be ahead of it (its change is applied on the next view
    /// update, or after pull-to-refresh), and mixing the two sends UIKit out of bounds.
    private var buckets: [TimeBucketSummary] = []

    // Column density state
    private var columnStepIndex: Int = 0
    private var columnSteps: [Int] {
        traitCollection.horizontalSizeClass == .regular ? [5, 7, 9] : [3, 5, 7]
    }
    private var currentColumnCount: Int {
        let steps = columnSteps
        return steps[min(max(columnStepIndex, 0), steps.count - 1)]
    }

    // Fast-scrub & pull-to-refresh state
    private var isFastScrubbing = false
    private var isPullRefreshing = false
    private var pendingReloadAfterRefresh = false
    private var lastScrubYear: Int?
    /// Where inside the handle the finger is, so the handle does not jump when grabbed.
    private var scrubGrabOffset: CGFloat = 0
    private var scrubPauseTask: Task<Void, Never>?
    private var hideScrubberTask: Task<Void, Never>?

    /// The photo at the top while the size of the grid changes.
    private var anchor: (indexPath: IndexPath, fraction: CGFloat)?
    private var lastWidth: CGFloat = 0

    private lazy var collectionView: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        cv.backgroundColor = .systemBackground
        cv.alwaysBounceVertical = true
        cv.dataSource = self
        cv.delegate = self
        cv.prefetchDataSource = self
        cv.register(TimelinePhotoCell.self, forCellWithReuseIdentifier: TimelinePhotoCell.reuseID)
        cv.register(
            TimelineSectionHeaderView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: TimelineSectionHeaderView.reuseID
        )
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        cv.refreshControl = refresh
        return cv
    }()

    private lazy var scrubberPill: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .caption1).withWeight(.semibold)
        label.textColor = .label
        label.textAlignment = .center
        label.backgroundColor = .secondarySystemBackground.withAlphaComponent(0.92)
        label.layer.cornerRadius = 14
        label.layer.cornerCurve = .continuous
        label.layer.masksToBounds = true
        label.layer.borderWidth = 0.5
        label.layer.borderColor = UIColor.separator.cgColor
        label.alpha = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private static let handleSize = CGSize(width: 28, height: 48)

    /// Only shows where to grab. Taps on it reach the photo below; `scrubberPan` picks up the drags.
    private lazy var scrubberHandle: UIView = {
        let handle = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        handle.layer.cornerRadius = Self.handleSize.width / 2
        handle.layer.cornerCurve = .continuous
        handle.clipsToBounds = true
        handle.layer.borderWidth = 0.5
        handle.layer.borderColor = UIColor.separator.cgColor
        handle.alpha = 0
        handle.isUserInteractionEnabled = false
        handle.translatesAutoresizingMaskIntoConstraints = false
        let arrows = UIImageView(image: UIImage(systemName: "chevron.up.chevron.down"))
        arrows.tintColor = .label
        arrows.contentMode = .center
        arrows.translatesAutoresizingMaskIntoConstraints = false
        handle.contentView.addSubview(arrows)
        NSLayoutConstraint.activate([
            arrows.centerXAnchor.constraint(equalTo: handle.contentView.centerXAnchor),
            arrows.centerYAnchor.constraint(equalTo: handle.contentView.centerYAnchor),
        ])
        return handle
    }()

    private lazy var scrubberPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrubberPan(_:)))
        pan.delegate = self
        return pan
    }()

    private var scrubberTopConstraint: NSLayoutConstraint?

    init(content: TimelineCollectionView) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        view.addSubview(scrubberHandle)
        view.addSubview(scrubberPill)

        let handleTop = scrubberHandle.topAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.topAnchor,
            constant: Self.scrubberMargin
        )
        scrubberTopConstraint = handleTop

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            handleTop,
            scrubberHandle.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -4),
            scrubberHandle.widthAnchor.constraint(equalToConstant: Self.handleSize.width),
            scrubberHandle.heightAnchor.constraint(equalToConstant: Self.handleSize.height),

            scrubberPill.centerYAnchor.constraint(equalTo: scrubberHandle.centerYAnchor),
            scrubberPill.trailingAnchor.constraint(equalTo: scrubberHandle.leadingAnchor, constant: -8),
            scrubberPill.heightAnchor.constraint(equalToConstant: 28),
            scrubberPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 92),
        ])

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        collectionView.addGestureRecognizer(pinch)
        view.addGestureRecognizer(scrubberPan)
        collectionView.panGestureRecognizer.require(toFail: scrubberPan)

        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.anchor = self.anchor ?? self.topAnchorItem()
            self.collectionView.setCollectionViewLayout(self.makeLayout(), animated: false)
            self.view.setNeedsLayout()
        }
    }

    // MARK: - Keeping the Place

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard view.bounds.width != lastWidth else { return }
        if lastWidth > 0 { anchor = anchor ?? topAnchorItem() }
        lastWidth = view.bounds.width
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let anchor else { return }
        self.anchor = nil
        collectionView.layoutIfNeeded()
        guard anchor.indexPath.section < collectionView.numberOfSections,
              anchor.indexPath.item < collectionView.numberOfItems(inSection: anchor.indexPath.section),
              let frame = collectionView.layoutAttributesForItem(at: anchor.indexPath)?.frame
        else { return }
        let range = scrollRange
        let offset = frame.minY + frame.height * anchor.fraction - collectionView.adjustedContentInset.top
        collectionView.contentOffset.y = min(max(offset, range.lowerBound), range.upperBound)
    }

    /// Nil at the very top, which stays the top by itself.
    private func topAnchorItem() -> (indexPath: IndexPath, fraction: CGFloat)? {
        guard collectionView.contentOffset.y > scrollRange.lowerBound + 1,
              let indexPath = topVisibleItem(),
              let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame, frame.height > 0
        else { return nil }
        return (indexPath, (visibleTop - frame.minY) / frame.height)
    }

    private var visibleTop: CGFloat {
        collectionView.contentOffset.y + collectionView.adjustedContentInset.top
    }

    /// The first photo that is not hidden below the navigation bar.
    private func topVisibleItem() -> IndexPath? {
        let top = visibleTop
        return collectionView.indexPathsForVisibleItems.sorted().first {
            (collectionView.layoutAttributesForItem(at: $0)?.frame.maxY ?? 0) > top
        }
    }

    private var scrollRange: ClosedRange<CGFloat> {
        let inset = collectionView.adjustedContentInset
        let bottom = collectionView.contentSize.height + inset.bottom - collectionView.bounds.height
        return -inset.top...max(-inset.top, bottom)
    }

    // MARK: - Updates

    func update(_ new: TimelineCollectionView) {
        let selectionChanged = content.isSelecting != new.isSelecting || content.selectedIDs != new.selectedIDs
        content = new

        if lastRevision != new.revision {
            lastRevision = new.revision
            if isPullRefreshing || collectionView.refreshControl?.isRefreshing == true {
                pendingReloadAfterRefresh = true
            } else {
                reload()
            }
        } else if selectionChanged {
            reconfigureVisibleCells()
        }

        if lastLoadCount != new.loadCount {
            lastLoadCount = new.loadCount
            loadVisibleMonths()
        }
    }

    private func reload() {
        buckets = model.buckets
        UIView.performWithoutAnimation {
            collectionView.reloadData()
        }
    }

    private func item(at indexPath: IndexPath) -> TimelineItem? {
        guard buckets.indices.contains(indexPath.section) else { return nil }
        return model.item(in: buckets[indexPath.section].timeBucket, at: indexPath.item)
    }

    private func ensureLoaded(section: Int) {
        guard buckets.indices.contains(section) else { return }
        let next = section + 1 < buckets.count ? buckets[section + 1].timeBucket : nil
        model.ensureLoaded(buckets[section].timeBucket, next: next)
    }

    /// Cells ask for their month only when they are created, which does not happen again for those on screen.
    private func loadVisibleMonths() {
        for section in Set(collectionView.indexPathsForVisibleItems.map(\.section)) { ensureLoaded(section: section) }
        reconfigureVisibleCells()
    }

    /// Cells are prepared before they come into view and miss what changed in between.
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if !isFastScrubbing { ensureLoaded(section: indexPath.section) }
        if let cell = cell as? TimelinePhotoCell, let item = item(at: indexPath) { configure(cell, with: item) }
    }

    private func reconfigureVisibleCells() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) as? TimelinePhotoCell,
                  let item = item(at: indexPath)
            else { continue }
            configure(cell, with: item)
        }
    }

    private func configure(_ cell: TimelinePhotoCell, with item: TimelineItem) {
        cell.configure(
            item: item,
            key: imageKey(for: item),
            client: content.client,
            imagePipeline: content.imagePipeline,
            thumbHashOnly: isFastScrubbing,
            isSelecting: content.isSelecting,
            isSelected: content.selectedIDs.contains(item.id)
        )
    }

    private func imageKey(for item: TimelineItem) -> ImagePipeline.RequestKey {
        ImagePipeline.RequestKey(
            accountID: content.accountID,
            resourceID: item.id,
            variant: .thumbnail,
            maxPixelSize: targetCellPixelSize(),
            isPrivate: item.visibility == .locked,
            version: item.thumbhash
        )
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        let columns = currentColumnCount
        let spacing: CGFloat = columns >= 7 ? 1.5 : 2.0

        return UICollectionViewCompositionalLayout { _, _ in
            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
                heightDimension: .fractionalWidth(1.0 / CGFloat(columns))
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)

            let groupSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .fractionalWidth(1.0 / CGFloat(columns))
            )
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(spacing)

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 16, trailing: 0)

            let headerHeight = ceil(UIFont.preferredFont(forTextStyle: .headline).lineHeight) + 20
            let headerSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .absolute(headerHeight)
            )
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: headerSize,
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )
            section.boundarySupplementaryItems = [header]
            return section
        }
    }

    // MARK: - Gestures & Refresh

    @objc private func handlePullToRefresh() {
        isPullRefreshing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.content.onRefresh()
            self.isPullRefreshing = false
            self.collectionView.refreshControl?.endRefreshing()
            if self.pendingReloadAfterRefresh {
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled, !self.isPullRefreshing else { return }
                self.pendingReloadAfterRefresh = false
                self.reload()
            }
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let steps = columnSteps
        if recognizer.scale < 0.85, columnStepIndex < steps.count - 1 {
            columnStepIndex += 1
            Haptics.lightImpact()
            collectionView.setCollectionViewLayout(makeLayout(), animated: true)
        } else if recognizer.scale > 1.15, columnStepIndex > 0 {
            columnStepIndex -= 1
            Haptics.lightImpact()
            collectionView.setCollectionViewLayout(makeLayout(), animated: true)
        }
    }

    // MARK: - Scrubber

    private static let scrubberMargin: CGFloat = 12

    /// The distance the top of the handle can travel.
    private var scrubberTravel: CGFloat {
        view.safeAreaLayoutGuide.layoutFrame.height - 2 * Self.scrubberMargin - Self.handleSize.height
    }

    /// Short lists keep the normal scroll indicator.
    private var usesScrubber: Bool {
        let range = scrollRange
        return range.upperBound - range.lowerBound > collectionView.bounds.height && scrubberTravel > 0
    }

    private func isOnScrubber(_ point: CGPoint) -> Bool {
        scrubberHandle.alpha > 0 && scrubberHandle.frame.insetBy(dx: -10, dy: -8).contains(point)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        gestureRecognizer !== scrubberPan || isOnScrubber(touch.location(in: view))
    }

    @objc private func handleScrubberPan(_ recognizer: UIPanGestureRecognizer) {
        let y = recognizer.location(in: view).y
        switch recognizer.state {
        case .began:
            guard usesScrubber else { return }
            isFastScrubbing = true
            hideScrubberTask?.cancel()
            // It may have begun to fade since the touch.
            setScrubberVisible(true)
            // The finger has already moved a little when the drag is recognized.
            scrubGrabOffset = y - recognizer.translation(in: view).y - scrubberHandle.frame.minY
            lastScrubYear = topVisibleItem().flatMap { buckets.indices.contains($0.section) ? buckets[$0.section].year : nil }
            collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        case .changed:
            guard isFastScrubbing, usesScrubber else { return }
            let trackTop = view.safeAreaLayoutGuide.layoutFrame.minY + Self.scrubberMargin
            let progress = min(max((y - scrubGrabOffset - trackTop) / scrubberTravel, 0), 1)
            let range = scrollRange
            collectionView.contentOffset.y = range.lowerBound + progress * (range.upperBound - range.lowerBound)
            collectionView.layoutIfNeeded()
            if let year = updateScrubber(), year != lastScrubYear {
                lastScrubYear = year
                Haptics.selection()
            }
            // Months flying past are not worth a request; those the finger rests on are.
            scrubPauseTask?.cancel()
            scrubPauseTask = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                loadVisibleMonths()
            }
        case .ended, .cancelled, .failed:
            guard isFastScrubbing else { return }
            isFastScrubbing = false
            scrubPauseTask?.cancel()
            loadVisibleMonths()
            scheduleHideScrubber()
        default:
            break
        }
    }

    /// Moves handle and label to the current position; returns the year shown.
    @discardableResult
    private func updateScrubber() -> Int? {
        let range = scrollRange
        let progress = (collectionView.contentOffset.y - range.lowerBound) / max(range.upperBound - range.lowerBound, 1)
        scrubberTopConstraint?.constant = Self.scrubberMargin + min(max(progress, 0), 1) * scrubberTravel
        guard let section = topVisibleItem()?.section, buckets.indices.contains(section) else { return nil }
        scrubberPill.text = "  \(buckets[section].shortScrubberLabel)  "
        return buckets[section].year
    }

    private func setScrubberVisible(_ isVisible: Bool) {
        let alpha: CGFloat = isVisible ? 1 : 0
        guard scrubberHandle.alpha != alpha else { return }
        // At its new place first, or it would fly in from the old one.
        if isVisible { view.layoutIfNeeded() }
        UIView.animate(withDuration: isVisible ? 0.15 : 0.25, delay: 0, options: .allowUserInteraction) {
            self.scrubberHandle.alpha = alpha
            self.scrubberPill.alpha = alpha
        }
    }

    private func scheduleHideScrubber() {
        hideScrubberTask?.cancel()
        hideScrubberTask = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            setScrubberVisible(false)
        }
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isFastScrubbing, !isPullRefreshing, !buckets.isEmpty else { return }
        // Ignore overscroll pull-down at the top so pull-to-refresh stays clean
        guard scrollView.contentOffset.y > -scrollView.adjustedContentInset.top + 8 else { return }
        guard scrollView.isTracking || scrollView.isDecelerating else { return }
        let usesScrubber = usesScrubber
        if scrollView.showsVerticalScrollIndicator == usesScrubber {
            scrollView.showsVerticalScrollIndicator = !usesScrubber
        }
        guard usesScrubber else { return }
        updateScrubber()
        setScrubberVisible(true)
        scheduleHideScrubber()
    }

    // MARK: - UICollectionViewDataSource

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        buckets.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        buckets[section].count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: TimelinePhotoCell.reuseID,
            for: indexPath
        ) as! TimelinePhotoCell

        if !isFastScrubbing { ensureLoaded(section: indexPath.section) }

        if let item = item(at: indexPath) {
            configure(cell, with: item)
        } else {
            cell.configurePlaceholder()
        }
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind,
            withReuseIdentifier: TimelineSectionHeaderView.reuseID,
            for: indexPath
        ) as! TimelineSectionHeaderView
        let bucket = buckets[indexPath.section]
        header.configure(title: bucket.sectionTitle, subtitle: counted(bucket.count, "item"))
        return header
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if content.isSelecting {
            if let item = item(at: indexPath) {
                Haptics.selection()
                content.onToggleSelection(item)
            }
        } else {
            content.onSelectItem(buckets[indexPath.section].timeBucket, indexPath.item)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !content.isSelecting,
              !isOnScrubber(collectionView.convert(point, to: view)),
              let item = item(at: indexPath)
        else { return nil }
        let actions = content.menuActions(item)
        return UIContextMenuConfiguration(identifier: indexPath as any NSCopying, previewProvider: nil) { _ in
            UIMenu(children: actions.map { action in
                UIAction(
                    title: action.title,
                    image: UIImage(systemName: action.systemImage),
                    attributes: action.isDestructive ? .destructive : []
                ) { _ in action.perform() }
            })
        }
    }

    // MARK: - UICollectionViewDataSourcePrefetching

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard !isFastScrubbing else { return }
        for section in Set(indexPaths.map(\.section)) { ensureLoaded(section: section) }
        let keys = indexPaths.compactMap { item(at: $0) }.map { imageKey(for: $0) }
        guard !keys.isEmpty else { return }
        let (pipeline, client) = (content.imagePipeline, content.client)
        Task { await pipeline.prefetch(keys: keys, client: client) }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let keys = indexPaths.compactMap { item(at: $0) }.map { imageKey(for: $0) }
        guard !keys.isEmpty else { return }
        let pipeline = content.imagePipeline
        Task { await pipeline.cancelPrefetch(keys: keys) }
    }

    private func targetCellPixelSize() -> Int {
        let width = max(view.bounds.width, 320)
        let cellPoints = width / CGFloat(max(currentColumnCount, 1))
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2.0
        // Quantize to stable buckets so cache keys hit across minor layout changes
        let raw = Int(cellPoints * scale)
        if raw <= 260 { return 256 }
        if raw <= 420 { return 400 }
        return 560
    }
}

// MARK: - Section Header

private final class TimelineSectionHeaderView: UICollectionReusableView {
    static let reuseID = "TimelineSectionHeaderView"

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .label
        label.adjustsFontForContentSizeCategory = true
        return label
    }()

    private let countLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        return label
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let stack = UIStackView(arrangedSubviews: [titleLabel, UIView(), countLabel])
        stack.axis = .horizontal
        stack.alignment = .firstBaseline
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, subtitle: String) {
        titleLabel.text = title
        countLabel.text = subtitle
    }
}

// MARK: - Grid Photo Cell

private final class TimelinePhotoCell: UICollectionViewCell {
    static let reuseID = "TimelinePhotoCell"

    private let imageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.backgroundColor = .secondarySystemFill
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let favoriteIcon: UIImageView = {
        let config = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let iv = UIImageView(image: UIImage(systemName: "heart.fill", withConfiguration: config))
        iv.tintColor = .white
        iv.layer.shadowColor = UIColor.black.cgColor
        iv.layer.shadowRadius = 2.5
        iv.layer.shadowOpacity = 0.6
        iv.layer.shadowOffset = .zero
        iv.isHidden = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let livePhotoIcon: UIImageView = {
        let config = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let iv = UIImageView(image: UIImage(systemName: "livephoto", withConfiguration: config))
        iv.tintColor = .white
        iv.layer.shadowColor = UIColor.black.cgColor
        iv.layer.shadowRadius = 2.5
        iv.layer.shadowOpacity = 0.6
        iv.layer.shadowOffset = .zero
        iv.isHidden = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let durationLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        label.layer.cornerRadius = 5
        label.layer.masksToBounds = true
        label.textAlignment = .center
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let stackBadge: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        label.layer.cornerRadius = 5
        label.layer.masksToBounds = true
        label.textAlignment = .center
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let selectionOverlay: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        v.isHidden = true
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private let selectionBadge: UIImageView = {
        let iv = UIImageView()
        iv.isHidden = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private var loadTask: Task<Void, Never>?
    private var currentKey: ImagePipeline.RequestKey?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(imageView)
        contentView.addSubview(favoriteIcon)
        contentView.addSubview(livePhotoIcon)
        contentView.addSubview(stackBadge)
        contentView.addSubview(durationLabel)
        contentView.addSubview(selectionOverlay)
        contentView.addSubview(selectionBadge)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            favoriteIcon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            favoriteIcon.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),

            livePhotoIcon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            livePhotoIcon.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),

            stackBadge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            stackBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            stackBadge.heightAnchor.constraint(equalToConstant: 17),

            durationLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            durationLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            durationLabel.heightAnchor.constraint(equalToConstant: 18),

            selectionOverlay.topAnchor.constraint(equalTo: contentView.topAnchor),
            selectionOverlay.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            selectionOverlay.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            selectionOverlay.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            selectionBadge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            selectionBadge.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            selectionBadge.widthAnchor.constraint(equalToConstant: 22),
            selectionBadge.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        currentKey = nil
        imageView.image = nil
        favoriteIcon.isHidden = true
        livePhotoIcon.isHidden = true
        stackBadge.isHidden = true
        durationLabel.isHidden = true
        selectionOverlay.isHidden = true
        selectionBadge.isHidden = true
    }

    func configurePlaceholder() {
        loadTask?.cancel()
        loadTask = nil
        currentKey = nil
        imageView.image = nil
        favoriteIcon.isHidden = true
        livePhotoIcon.isHidden = true
        stackBadge.isHidden = true
        durationLabel.isHidden = true
        selectionOverlay.isHidden = true
        selectionBadge.isHidden = true
    }

    func configure(
        item: TimelineItem,
        key: ImagePipeline.RequestKey,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        thumbHashOnly: Bool,
        isSelecting: Bool,
        isSelected: Bool
    ) {
        favoriteIcon.isHidden = !item.isFavorite
        livePhotoIcon.isHidden = !item.isLivePhoto
        if item.stackCount > 1 {
            stackBadge.text = " ⧉ \(item.stackCount) "
            stackBadge.isHidden = false
        } else {
            stackBadge.isHidden = true
        }

        if item.isVideo, let duration = item.duration, duration.seconds > 0 {
            durationLabel.text = " \(duration.formattedBadge) "
            durationLabel.isHidden = false
        } else if item.isVideo {
            durationLabel.text = " Video "
            durationLabel.isHidden = false
        } else {
            durationLabel.isHidden = true
        }

        selectionOverlay.isHidden = !(isSelecting && isSelected)
        selectionBadge.isHidden = !isSelecting
        if isSelecting {
            let symbol = isSelected ? "checkmark.circle.fill" : "circle"
            let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            selectionBadge.image = UIImage(systemName: symbol, withConfiguration: cfg)
            selectionBadge.tintColor = isSelected ? .tintColor : UIColor.white.withAlphaComponent(0.9)
            durationLabel.isHidden = true
        }

        if currentKey != key {
            loadTask?.cancel()
            loadTask = nil
            // A new version of the same photo replaces the old one once it has loaded.
            if currentKey?.resourceID != key.resourceID || imageView.image == nil {
                imageView.image = imagePipeline.thumbHashImage(for: item.thumbhash)
            }
            currentKey = key
        }

        if let cached = imagePipeline.cachedImage(for: key) {
            loadTask?.cancel()
            loadTask = nil
            imageView.image = cached
            return
        }

        guard !thumbHashOnly, loadTask == nil else { return }

        loadTask = Task { @MainActor [weak self] in
            do {
                let image = try await imagePipeline.image(for: key, client: client)
                guard !Task.isCancelled, let self, self.currentKey == key else { return }
                self.loadTask = nil
                UIView.transition(
                    with: self.imageView,
                    duration: 0.18,
                    options: [.transitionCrossDissolve, .allowUserInteraction]
                ) {
                    self.imageView.image = image
                }
            } catch {
                // Keep ThumbHash visible; the next configure tries again
                if !Task.isCancelled { self?.loadTask = nil }
            }
        }
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
