import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// High-performance UIKit `UICollectionView` timeline grid driven by Immich bucket counts:
/// - Exact scroll height from frame 1 (even before buckets download)
/// - Pinch-to-zoom column density steps (iPhone: 3/5/7, iPad: 4/6/9)
/// - Right-edge floating Month/Year scrubber with year-boundary haptics
/// - ImageIO prefetching + ThumbHash-only fast-scrubbing mode
struct TimelineCollectionView: UIViewControllerRepresentable {
    let model: TimelineModel
    let accountID: UUID
    let client: ImmichClient
    let imagePipeline: ImagePipeline
    let revision: Int
    let isSelecting: Bool
    let selectedIDs: Set<String>
    let onSelectItem: (String, Int) -> Void
    let onToggleSelection: (String) -> Void
    let onContextAction: (TimelineItem, TimelineContextAction) -> Void
    let onRefresh: () async -> Void

    func makeUIViewController(context: Context) -> TimelineCollectionViewController {
        TimelineCollectionViewController(
            model: model,
            accountID: accountID,
            client: client,
            imagePipeline: imagePipeline,
            onSelectItem: onSelectItem,
            onToggleSelection: onToggleSelection,
            onContextAction: onContextAction,
            onRefresh: onRefresh
        )
    }

    func updateUIViewController(_ uiViewController: TimelineCollectionViewController, context: Context) {
        uiViewController.update(
            model: model,
            accountID: accountID,
            client: client,
            revision: revision,
            isSelecting: isSelecting,
            selectedIDs: selectedIDs
        )
    }
}

@MainActor
final class TimelineCollectionViewController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching
{
    private var model: TimelineModel
    private var accountID: UUID
    private var client: ImmichClient
    private let imagePipeline: ImagePipeline
    private let onSelectItem: (String, Int) -> Void
    private let onToggleSelection: (String) -> Void
    private let onContextAction: (TimelineItem, TimelineContextAction) -> Void
    private let onRefresh: () async -> Void

    private var lastRevision: Int = -1
    /// What the grid currently shows. The model can be ahead of it (its change is applied on the next view
    /// update, or after pull-to-refresh), and mixing the two sends UIKit out of bounds.
    private var buckets: [TimeBucketSummary] = []
    private var layoutIndex = TimelineLayoutIndex(buckets: [])
    private var isSelecting: Bool = false
    private var selectedIDs: Set<String> = []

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
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var hideScrubberTask: Task<Void, Never>?

    private lazy var collectionView: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        cv.backgroundColor = .systemBackground
        cv.alwaysBounceVertical = true
        cv.showsVerticalScrollIndicator = true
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

    private lazy var scrubberTrack: UIView = {
        let v = UIView()
        v.backgroundColor = .clear
        v.translatesAutoresizingMaskIntoConstraints = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrubberPan(_:)))
        v.addGestureRecognizer(pan)
        return v
    }()

    private var scrubberPillTopConstraint: NSLayoutConstraint?

    init(
        model: TimelineModel,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        onSelectItem: @escaping (String, Int) -> Void,
        onToggleSelection: @escaping (String) -> Void,
        onContextAction: @escaping (TimelineItem, TimelineContextAction) -> Void,
        onRefresh: @escaping () async -> Void
    ) {
        self.model = model
        self.accountID = accountID
        self.client = client
        self.imagePipeline = imagePipeline
        self.onSelectItem = onSelectItem
        self.onToggleSelection = onToggleSelection
        self.onContextAction = onContextAction
        self.onRefresh = onRefresh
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
        view.addSubview(scrubberTrack)
        view.addSubview(scrubberPill)

        let pillTop = scrubberPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16)
        scrubberPillTopConstraint = pillTop

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            scrubberTrack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            scrubberTrack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            scrubberTrack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrubberTrack.widthAnchor.constraint(equalToConstant: 26),

            pillTop,
            scrubberPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            scrubberPill.heightAnchor.constraint(equalToConstant: 28),
            scrubberPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 92),
        ])

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        collectionView.addGestureRecognizer(pinch)

        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.collectionView.setCollectionViewLayout(self.makeLayout(), animated: false)
        }
    }

    func update(
        model: TimelineModel,
        accountID: UUID,
        client: ImmichClient,
        revision: Int,
        isSelecting: Bool,
        selectedIDs: Set<String>
    ) {
        self.model = model
        self.accountID = accountID
        self.client = client
        let selectionChanged = (self.isSelecting != isSelecting) || (self.selectedIDs != selectedIDs)
        self.isSelecting = isSelecting
        self.selectedIDs = selectedIDs

        let dataChanged = (lastRevision != revision)
        if dataChanged {
            lastRevision = revision
            if isPullRefreshing || collectionView.refreshControl?.isRefreshing == true {
                pendingReloadAfterRefresh = true
            } else {
                reload()
            }
        } else if selectionChanged {
            reconfigureVisibleCells()
        }
    }

    private func reload() {
        buckets = model.buckets
        layoutIndex = model.layoutIndex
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

    private func reconfigureVisibleCells() {
        let pixelSize = targetCellPixelSize()
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) as? TimelinePhotoCell,
                  let item = item(at: indexPath)
            else { continue }
            cell.configure(
                item: item,
                accountID: accountID,
                client: client,
                imagePipeline: imagePipeline,
                maxPixelSize: pixelSize,
                thumbHashOnly: isFastScrubbing,
                isSelecting: isSelecting,
                isSelected: selectedIDs.contains(item.id)
            )
        }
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
            await self.onRefresh()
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

    @objc private func handleScrubberPan(_ recognizer: UIPanGestureRecognizer) {
        guard !buckets.isEmpty else { return }

        let trackBounds = scrubberTrack.bounds
        guard trackBounds.height > 1 else { return }
        let locationY = min(max(recognizer.location(in: scrubberTrack).y, 0), trackBounds.height)
        let progress = Double(locationY / trackBounds.height)

        switch recognizer.state {
        case .began:
            isFastScrubbing = true
            haptic.prepare()
            showScrubberPill(atY: locationY, progress: progress)
        case .changed:
            showScrubberPill(atY: locationY, progress: progress)
            if let targetSection = layoutIndex.section(forScrubberProgress: progress) {
                let targetYear = buckets[targetSection].year
                if targetYear != lastScrubYear {
                    lastScrubYear = targetYear
                    Haptics.selection()
                }
                let idxPath = IndexPath(item: 0, section: targetSection)
                if collectionView.numberOfSections > targetSection,
                   collectionView.numberOfItems(inSection: targetSection) > 0
                {
                    collectionView.scrollToItem(at: idxPath, at: .top, animated: false)
                }
            }
        case .ended, .cancelled, .failed:
            isFastScrubbing = false
            // Reload visible cells so full thumbnails fetch now that scrubbing stopped
            reconfigureVisibleCells()
            scheduleHideScrubber()
        default:
            break
        }
    }

    private func showScrubberPill(atY y: CGFloat, progress: Double) {
        hideScrubberTask?.cancel()
        if let section = layoutIndex.section(forScrubberProgress: progress), buckets.indices.contains(section) {
            scrubberPill.text = "  \(buckets[section].shortScrubberLabel)  "
        }
        scrubberPillTopConstraint?.constant = max(12, min(y, scrubberTrack.bounds.height - 32))
        UIView.animate(withDuration: 0.14) {
            self.scrubberPill.alpha = 1
        }
    }

    private func scheduleHideScrubber() {
        hideScrubberTask?.cancel()
        hideScrubberTask = Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.25) {
                self.scrubberPill.alpha = 0
            }
        }
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isFastScrubbing, !isPullRefreshing, !buckets.isEmpty else { return }
        // Ignore overscroll pull-down at the top so pull-to-refresh stays clean
        guard scrollView.contentOffset.y > -scrollView.adjustedContentInset.top + 8 else { return }
        if scrollView.isTracking || scrollView.isDecelerating {
            let maxOffset = max(scrollView.contentSize.height - scrollView.bounds.height, 1)
            let progress = min(max(Double(scrollView.contentOffset.y / maxOffset), 0), 1)
            let y = CGFloat(progress) * max(scrubberTrack.bounds.height - 32, 0)
            if let section = collectionView.indexPathsForVisibleItems.min()?.section, buckets.indices.contains(section) {
                scrubberPill.text = "  \(buckets[section].shortScrubberLabel)  "
                scrubberPillTopConstraint?.constant = max(12, y)
                if scrubberPill.alpha < 1 {
                    UIView.animate(withDuration: 0.15) { self.scrubberPill.alpha = 1 }
                }
                scheduleHideScrubber()
            }
        }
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

        ensureLoaded(section: indexPath.section)

        let pixelSize = targetCellPixelSize()
        if let item = item(at: indexPath) {
            cell.configure(
                item: item,
                accountID: accountID,
                client: client,
                imagePipeline: imagePipeline,
                maxPixelSize: pixelSize,
                thumbHashOnly: isFastScrubbing,
                isSelecting: isSelecting,
                isSelected: selectedIDs.contains(item.id)
            )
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
        let subtitle = bucket.count == 1 ? "1 item" : "\(bucket.count) items"
        header.configure(title: bucket.sectionTitle, subtitle: subtitle)
        return header
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if isSelecting {
            if let item = item(at: indexPath) {
                Haptics.selection()
                onToggleSelection(item.id)
            }
        } else {
            onSelectItem(buckets[indexPath.section].timeBucket, indexPath.item)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !isSelecting, let item = item(at: indexPath) else {
            return nil
        }
        if model.filter == .trash {
            return UIContextMenuConfiguration(identifier: indexPath as any NSCopying, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: "Restore", image: UIImage(systemName: "arrow.uturn.backward")) { _ in
                        self?.onContextAction(item, .restore)
                    },
                    UIAction(
                        title: "Delete Permanently…",
                        image: UIImage(systemName: "trash.slash"),
                        attributes: .destructive
                    ) { _ in
                        self?.onContextAction(item, .deletePermanently)
                    },
                ])
            }
        }
        return UIContextMenuConfiguration(identifier: indexPath as any NSCopying, previewProvider: nil) { [weak self] _ in
            let favTitle = item.isFavorite ? "Remove from Favorites" : "Favorite"
            let favIcon = item.isFavorite ? "heart.slash" : "heart"
            let favAction = UIAction(title: favTitle, image: UIImage(systemName: favIcon)) { _ in
                self?.onContextAction(item, .toggleFavorite)
            }
            let albumAction = UIAction(title: "Add to Album", image: UIImage(systemName: "rectangle.stack.badge.plus")) { _ in
                self?.onContextAction(item, .addToAlbum)
            }
            let archiveTitle = item.visibility == .archive ? "Unarchive" : "Archive"
            let archiveIcon = item.visibility == .archive ? "tray.and.arrow.up" : "archivebox"
            let archiveAction = UIAction(title: archiveTitle, image: UIImage(systemName: archiveIcon)) { _ in
                self?.onContextAction(item, .toggleArchive)
            }
            let trashAction = UIAction(
                title: "Move to Trash",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                self?.onContextAction(item, .trash)
            }
            return UIMenu(children: [favAction, albumAction, archiveAction, trashAction])
        }
    }

    // MARK: - UICollectionViewDataSourcePrefetching

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard !isFastScrubbing else { return }
        let pixelSize = targetCellPixelSize()
        var keys: [ImagePipeline.RequestKey] = []
        for idx in indexPaths {
            ensureLoaded(section: idx.section)
            if let item = item(at: idx) {
                keys.append(
                    ImagePipeline.RequestKey(
                        accountID: accountID,
                        resourceID: item.id,
                        variant: .thumbnail,
                        maxPixelSize: pixelSize,
                        isPrivate: item.visibility == .locked
                    )
                )
            }
        }
        if !keys.isEmpty {
            let pipeline = imagePipeline
            let client = client
            Task { await pipeline.prefetch(keys: keys, client: client) }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let pixelSize = targetCellPixelSize()
        var keys: [ImagePipeline.RequestKey] = []
        for idx in indexPaths {
            if let item = item(at: idx) {
                keys.append(
                    ImagePipeline.RequestKey(
                        accountID: accountID,
                        resourceID: item.id,
                        variant: .thumbnail,
                        maxPixelSize: pixelSize,
                        isPrivate: item.visibility == .locked
                    )
                )
            }
        }
        if !keys.isEmpty {
            let pipeline = imagePipeline
            Task { await pipeline.cancelPrefetch(keys: keys) }
        }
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
    private var currentAssetID: String?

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
        currentAssetID = nil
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
        currentAssetID = nil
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
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        maxPixelSize: Int,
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

        let key = ImagePipeline.RequestKey(
            accountID: accountID,
            resourceID: item.id,
            variant: .thumbnail,
            maxPixelSize: maxPixelSize,
            isPrivate: item.visibility == .locked
        )

        if let cached = imagePipeline.cachedImage(for: key) {
            loadTask?.cancel()
            loadTask = nil
            currentAssetID = item.id
            imageView.image = cached
            return
        }

        if currentAssetID != item.id {
            loadTask?.cancel()
            loadTask = nil
            currentAssetID = item.id
            imageView.image = imagePipeline.thumbHashImage(for: item.thumbhash)
        }

        guard !thumbHashOnly, loadTask == nil else { return }

        loadTask = Task { @MainActor [weak self] in
            do {
                let image = try await imagePipeline.image(for: key, client: client)
                guard !Task.isCancelled, let self, self.currentAssetID == item.id else { return }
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
