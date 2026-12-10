#if DEBUG || SEARCH_PROFILING
import AppKit
import QuartzCore

extension Notification.Name {
    static let benchmarkOpenGoal = Notification.Name("DisciplinaBenchmarkOpenGoal")
}

/// Profiling aid: `--scroll-benchmark tasks|goal` scrolls the largest visible list
/// at a steady speed, counts frame hitches, prints one result line and quits.
@MainActor
final class ScrollBenchmark: NSObject {
    private static var current: ScrollBenchmark?
    private let target: String
    private weak var scrollView: NSScrollView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var start: CFTimeInterval?
    private var direction: CGFloat = 1
    private var frames = 0
    private var hitchTime: CFTimeInterval = 0
    private var worst: CFTimeInterval = 0
    private var longFrames = 0
    private let duration: CFTimeInterval = 20
    private let speed: CGFloat = 2400

    static func startIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--scroll-benchmark"), index + 1 < arguments.count else { return }
        let benchmark = ScrollBenchmark(target: arguments[index + 1])
        current = benchmark
        benchmark.prepare()
    }

    private init(target: String) { self.target = target }

    private func prepare() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if target == "goal" {
                NotificationCenter.default.post(name: .benchmarkOpenGoal, object: nil)
                try? await Task.sleep(for: .seconds(2))
            }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0 is TaskWindow }),
                  let content = window.contentView,
                  let scrollView = Self.largestScrollView(in: content) else {
                Self.report("error=no-scroll-view"); return
            }
            self.scrollView = scrollView
            let link = scrollView.displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    private static func largestScrollView(in root: NSView) -> NSScrollView? {
        var best: (NSScrollView, CGFloat)?
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor, scroll.window != nil,
               let height = scroll.documentView?.frame.height, height > scroll.contentView.bounds.height * 2,
               height > best?.1 ?? 0 {
                best = (scroll, height)
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return best?.0
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let now = link.timestamp
        let expected = link.targetTimestamp - link.timestamp
        defer { last = now }
        guard let last else { start = now; return }
        let delta = now - last
        frames += 1
        worst = max(worst, delta)
        if delta > expected * 1.5 { hitchTime += delta - expected; longFrames += 1 }

        let clip = scrollView.contentView
        let maximum = max(0, document.frame.height - clip.bounds.height)
        var y = clip.bounds.origin.y + direction * speed * CGFloat(delta)
        if y >= maximum { y = maximum; direction = -1 } else if y <= 0 { y = 0; direction = 1 }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)

        if let start, now - start >= duration {
            link.invalidate()
            let elapsed = now - start
            Self.report(String(format: "target=%@ seconds=%.1f frames=%d fps=%.1f hitch_ms_per_s=%.1f long_frames=%d worst_ms=%.1f",
                               target, elapsed, frames, Double(frames) / elapsed, hitchTime * 1000 / elapsed, longFrames, worst * 1000))
        }
    }

    private static func report(_ line: String) {
        FileHandle.standardError.write(Data("SCROLL_BENCHMARK \(line)\n".utf8))
        NSApp.terminate(nil)
    }
}
#endif
