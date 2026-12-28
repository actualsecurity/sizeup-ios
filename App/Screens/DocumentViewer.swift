import ImageIO
import PDFKit
import SizeUpKit
import SwiftUI

/// Something to look at full screen: a sheet of a few pages, or one picture. It needs no call: whoever opens it says
/// where the pages come from.
struct Viewable: Identifiable {
    let id: String
    /// The call it was opened from; nil with none.
    var call: SizeUp.ID?
    let title: String
    let pages: Int
    let firstPage: Int
    /// A small picture of a page is to be had. Without, only the file itself.
    let hasPagePictures: Bool
    /// A page's small picture. The second says how far it has come, from 0 to 1.
    let picture: (Int, @escaping @Sendable (Double) -> Void) async throws(HubFailure) -> Data
    /// The file as stored: a PDF or a picture.
    let file: (@escaping @Sendable (Double) -> Void) async throws(HubFailure) -> Data
}

/// One page at a time on black, pinch to see closer. Nothing here saves or sends it anywhere.
struct DocumentViewer: View {
    let document: Viewable
    @Environment(\.dismiss) private var dismiss
    @State private var page: Int
    /// From the file itself, not the small picture.
    @State private var isFull: Bool
    @State private var shown: Shown?
    @State private var failure: HubFailure?
    @State private var tries = 0
    /// How much of what is asked for has come.
    @State private var came: (wanted: Wanted, part: Double)?

    private struct Shown { let page: Int, isFull: Bool, image: UIImage }
    private struct Wanted: Equatable { let page: Int, isFull: Bool, tries: Int }

    init(document: Viewable) {
        self.document = document
        _page = State(initialValue: document.firstPage)
        _isFull = State(initialValue: !document.hasPagePictures)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let shown, shown.page == page {
                    Zoomable(image: shown.image, label: "\(document.title), page \(page) of \(document.pages)")
                        .ignoresSafeArea(edges: .horizontal)
                }
                if let failure {
                    VStack(spacing: 12) {
                        Text(failure == .notServed ? "No longer there" : "Couldn't open it").font(.headline)
                        if failure != .notServed {
                            Text(failure.advice)
                            Button("Try again") { tries += 1 }.buttonStyle(.borderedProminent)
                        }
                    }
                    .foregroundStyle(.white)
                } else if shown?.page != page || shown?.isFull != isFull {
                    Loading(part: came?.wanted == Wanted(page: page, isFull: isFull, tries: tries) ? came?.part : nil)
                        .tint(.white).foregroundStyle(.white)
                        .padding().background(.black.opacity(0.7), in: .rect(cornerRadius: 8))
                }
            }
            // (a mayday, a lost connection and what didn't go out are over a plan too)
            .safeAreaInset(edge: .top, spacing: 0) { Banners(call: document.call, isOverDocument: true) }
            .navigationTitle(document.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if document.hasPagePictures, !isFull {
                    ToolbarItem(placement: .cancellationAction) { Button("Full detail") { isFull = true } }
                }
                if document.pages > 1 {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { page -= 1 } label: { Label("Previous page", systemImage: "chevron.left").frame(width: 60, height: 44) }.disabled(page <= 1)
                        Spacer()
                        Text("\(page) of \(document.pages)").monospacedDigit().accessibilityLabel("Page \(page) of \(document.pages)")
                        Spacer()
                        Button { page += 1 } label: { Label("Next page", systemImage: "chevron.right").frame(width: 60, height: 44) }.disabled(page >= document.pages)
                    }
                }
            }
        }
        // (over a look-up, itself a sheet, a preferred scheme stays on that sheet after the viewer has gone)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(document.call == nil ? nil : .dark)
        .statusBarHidden(document.call == nil)
        .task(id: Wanted(page: page, isFull: isFull, tries: tries)) { await load() }
    }

    private func load() async {
        let wanted = (page: page, isFull: isFull), asked = Wanted(page: page, isFull: isFull, tries: tries)
        let progress: @Sendable (Double) -> Void = { part in
            Task { @MainActor in
                if came?.wanted != asked || part > (came?.part ?? 0) { came = (asked, part) }
            }
        }
        failure = nil
        if shown?.page != wanted.page { shown = nil }
        var busy = 0
        while !Task.isCancelled {
            do throws(HubFailure) {
                let data = try await wanted.isFull ? document.file(progress) : document.picture(wanted.page, progress)
                guard !Task.isCancelled else { return }
                guard let image = await Picture.draw(data, page: wanted.page) else { throw .unexpected }
                shown = Shown(page: wanted.page, isFull: wanted.isFull, image: image)
                return
            } catch {
                guard !Task.isCancelled else { return }
                // (no picture of this page is to be had: the file itself may still open)
                if error == .notServed, !wanted.isFull {
                    isFull = true
                    return
                }
                // (another page is being drawn, which can take 20 seconds)
                if error == .busy, busy < 12 {
                    busy += 1
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                failure = error
                return
            }
        }
    }
}

private struct Loading: View {
    let part: Double?

    var body: some View {
        if let part, part < 1 {
            ProgressView(value: part) { Text("Loading \(Int(part * 100))%").monospacedDigit() }.frame(width: 200)
        } else {
            ProgressView("Loading")
        }
    }
}

/// A file's page as a picture: no more dots than a phone can use, however large the file.
private enum Picture {
    static let side = 4096

    @concurrent static func draw(_ data: Data, page: Int) async -> UIImage? {
        if data.starts(with: Array("%PDF".utf8)) {
            guard let document = PDFDocument(data: data), let sheet = document.page(at: min(page, document.pageCount) - 1) else { return nil }
            // (drawn at a set number of dots: PDFKit's own thumbnail comes out at the screen's scale, three times a side)
            let box = sheet.bounds(for: .cropBox), isTurned = sheet.rotation % 180 != 0
            let width = isTurned ? box.height : box.width, height = isTurned ? box.width : box.height
            guard width > 0, height > 0 else { return nil }
            let scale = CGFloat(side) / max(width, height)
            let size = CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            return UIGraphicsImageRenderer(size: size, format: format).image { drawn in
                UIColor.white.setFill()
                drawn.fill(CGRect(origin: .zero, size: size))
                drawn.cgContext.translateBy(x: 0, y: size.height)
                drawn.cgContext.scaleBy(x: scale, y: -scale)
                sheet.draw(with: .cropBox, to: drawn.cgContext)
            }
        }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// A picture that fits the screen, to be pinched or double tapped closer.
private struct Zoomable: UIViewRepresentable {
    let image: UIImage
    let label: String

    func makeUIView(context _: Context) -> Zoom { Zoom() }

    func updateUIView(_ view: Zoom, context _: Context) {
        view.show(image)
        view.picture.accessibilityLabel = label
    }

    final class Zoom: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()

        init() {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 8
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            picture.contentMode = .scaleAspectFit
            picture.isAccessibilityElement = true
            picture.accessibilityTraits = .image
            addSubview(picture)
            let tap = UITapGestureRecognizer(target: self, action: #selector(closer))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("not from a storyboard") }

        func show(_ image: UIImage) {
            guard picture.image !== image else { return }
            picture.image = image
            zoomScale = 1
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // (not while zoomed: the frame is the zoomed one then)
            if zoomScale == 1, picture.frame.size != bounds.size {
                picture.frame = CGRect(origin: .zero, size: bounds.size)
                contentSize = bounds.size
            }
        }

        func viewForZooming(in _: UIScrollView) -> UIView? { picture }

        @objc private func closer(_ tap: UITapGestureRecognizer) {
            guard zoomScale == 1 else { return setZoomScale(1, animated: true) }
            let point = tap.location(in: picture)
            zoom(to: CGRect(x: point.x - bounds.width / 6, y: point.y - bounds.height / 6, width: bounds.width / 3, height: bounds.height / 3), animated: true)
        }
    }
}
