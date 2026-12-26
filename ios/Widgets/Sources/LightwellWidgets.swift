import ImageIO
import LightwellApple
import LightwellCore
import SwiftUI
import UIKit
import WidgetKit

struct LightwellPhotoEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetPhotoSnapshot?
    let image: UIImage?
}

struct LightwellPhotoProvider: TimelineProvider {
    /// Widgets may use about 30 MB in total. Six full previews are more than that and iOS then shows a blank widget.
    private static func loadImage(at url: URL) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    func placeholder(in context: Context) -> LightwellPhotoEntry {
        LightwellPhotoEntry(
            date: Date(),
            snapshot: WidgetPhotoSnapshot(
                id: "placeholder",
                title: "Kyoto, Japan",
                subtitle: "Nov 2026",
                captureDate: Date(),
                imageFileName: ""
            ),
            image: nil
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (LightwellPhotoEntry) -> Void) {
        if let first = WidgetSnapshotStore.loadSnapshots().first,
           let img = Self.loadImage(at: first.imageURL)
        {
            completion(LightwellPhotoEntry(date: Date(), snapshot: first.snapshot, image: img))
        } else {
            completion(placeholder(in: context))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LightwellPhotoEntry>) -> Void) {
        let loaded = WidgetSnapshotStore.loadSnapshots()
        let now = Date()

        if loaded.isEmpty {
            let entry = LightwellPhotoEntry(date: now, snapshot: nil, image: nil)
            let next = Calendar.current.date(byAdding: .minute, value: 30, to: now) ?? now.addingTimeInterval(1800)
            completion(Timeline(entries: [entry], policy: .after(next)))
            return
        }

        var entries: [LightwellPhotoEntry] = []
        for (offset, item) in loaded.enumerated() {
            let entryDate = Calendar.current.date(byAdding: .hour, value: offset, to: now) ?? now
            entries.append(LightwellPhotoEntry(
                date: entryDate,
                snapshot: item.snapshot,
                image: Self.loadImage(at: item.imageURL)
            ))
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct FeaturedPhotoWidgetView: View {
    let entry: LightwellPhotoEntry

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image = entry.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                LinearGradient(
                    colors: [.black.opacity(0.7), .black.opacity(0.1), .clear],
                    startPoint: .bottom,
                    endPoint: .center
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.055, green: 0.094, blue: 0.180),
                        Color(red: 0.125, green: 0.215, blue: 0.380),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Lightwell")
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                    Text("Open app to sync featured photos")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(14)
            }

            if let snapshot = entry.snapshot, entry.image != nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let sub = snapshot.subtitle {
                        Text(sub)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                }
                .padding(14)
            }
        }
        .containerBackground(for: .widget) {
            Color.black
        }
        .widgetURL(entry.snapshot.flatMap { URL(string: "lightwell://asset/\($0.id)") })
    }
}

struct FeaturedPhotoWidget: Widget {
    let kind = "LightwellFeaturedPhotoWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LightwellPhotoProvider()) { entry in
            FeaturedPhotoWidgetView(entry: entry)
        }
        .configurationDisplayName("Featured Photos")
        .description("Highlights photos from your self-hosted Immich library on your Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct LightwellWidgetsBundle: WidgetBundle {
    var body: some Widget {
        FeaturedPhotoWidget()
    }
}
