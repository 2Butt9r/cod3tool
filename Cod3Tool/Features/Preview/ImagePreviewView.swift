// ImagePreviewView.swift
// Image preview tab (todo: 圖片預覽, rules.md §7): fit-to-screen image with
// a fullscreen button at the bottom-right; fullscreen supports pinch zoom,
// double-tap zoom, and a bottom bar with zoom %, + / −, and exit.

import SwiftUI
import UIKit

struct ImagePreviewView: View {
    let data: Data
    let name: String
    @State private var showFullscreen = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.9))
                Button {
                    showFullscreen = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.title3)
                        .padding(10)
                        .background(.thinMaterial, in: Circle())
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("全螢幕放大")
                .padding(16)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("圖片載入失敗：\(name) 不是可顯示的圖片，或檔案已損壞。")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
        .fullScreenCover(isPresented: $showFullscreen) {
            if let image = UIImage(data: data) {
                FullscreenImageView(image: image) { showFullscreen = false }
            }
        }
    }
}

/// Fullscreen zoomable image: pinch + double-tap via UIScrollView, bottom
/// bar shows zoom % (100% = fit to screen), + / − buttons, exit button.
struct FullscreenImageView: View {
    let image: UIImage
    var onExit: () -> Void
    @State private var zoomPercent: Int = 100
    @State private var zoomCommand: ZoomCommand?

    enum ZoomCommand: Equatable {
        case zoomIn(UUID)
        case zoomOut(UUID)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            ZoomableImageView(
                image: image,
                zoomCommand: zoomCommand,
                onZoomPercent: { zoomPercent = $0 }
            )
            .ignoresSafeArea()
            HStack(spacing: 20) {
                Text("\(zoomPercent)%")
                    .monospacedDigit()
                    .frame(minWidth: 56)
                    .accessibilityLabel("目前放大倍率 \(zoomPercent)%")
                Button {
                    zoomCommand = .zoomOut(UUID())
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.title3)
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("縮小")
                Button {
                    zoomCommand = .zoomIn(UUID())
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.title3)
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("放大")
                Spacer()
                Button {
                    onExit()
                } label: {
                    Label("退出全螢幕", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .accessibilityLabel("退出全螢幕")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(.black.opacity(0.55))
        }
    }
}

/// UIScrollView-backed zoomable image. 100% = fit-to-screen scale;
/// pinch and double-tap zoom, pan when zoomed in.
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    var zoomCommand: FullscreenImageView.ZoomCommand?
    var onZoomPercent: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onZoomPercent: onZoomPercent)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.backgroundColor = .black
        scrollView.delegate = context.coordinator
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.frame = CGRect(origin: .zero, size: image.size)
        scrollView.addSubview(imageView)
        context.coordinator.scrollView = scrollView
        context.coordinator.imageView = imageView

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onZoomPercent = onZoomPercent
        context.coordinator.fitIfNeeded()
        if let command = zoomCommand, command != context.coordinator.lastCommand {
            context.coordinator.lastCommand = command
            switch command {
            case .zoomIn: context.coordinator.zoom(by: 1.25)
            case .zoomOut: context.coordinator.zoom(by: 0.8)
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onZoomPercent: (Int) -> Void
        var lastCommand: FullscreenImageView.ZoomCommand?
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        /// Zoom scale at which the image exactly fits the screen (= 100%).
        private var fitScale: CGFloat = 1
        private var didFit = false

        init(onZoomPercent: @escaping (Int) -> Void) {
            self.onZoomPercent = onZoomPercent
        }

        func fitIfNeeded() {
            guard let scrollView, let imageView,
                  scrollView.bounds.width > 0, scrollView.bounds.height > 0,
                  imageView.bounds.width > 0, imageView.bounds.height > 0
            else { return }
            let scaleX = scrollView.bounds.width / imageView.bounds.width
            let scaleY = scrollView.bounds.height / imageView.bounds.height
            let newFit = min(scaleX, scaleY)
            // Refit on first layout and on rotation (bounds change) while
            // still at the fit scale.
            if !didFit || (abs(scrollView.zoomScale - fitScale) < 0.001 && abs(newFit - fitScale) > 0.001) {
                fitScale = newFit
                scrollView.minimumZoomScale = fitScale
                scrollView.maximumZoomScale = max(fitScale * 8, fitScale)
                scrollView.zoomScale = fitScale
                didFit = true
                centerImage()
                reportPercent()
            }
        }

        func zoom(by factor: CGFloat) {
            guard let scrollView else { return }
            let target = min(max(scrollView.zoomScale * factor, scrollView.minimumZoomScale),
                             scrollView.maximumZoomScale)
            scrollView.setZoomScale(target, animated: true)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > fitScale * 1.01 {
                scrollView.setZoomScale(fitScale, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let target = min(fitScale * 2.5, scrollView.maximumZoomScale)
                let size = CGSize(
                    width: scrollView.bounds.width / target,
                    height: scrollView.bounds.height / target
                )
                let rect = CGRect(
                    x: point.x - size.width / 2,
                    y: point.y - size.height / 2,
                    width: size.width,
                    height: size.height
                )
                scrollView.zoom(to: rect, animated: true)
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerImage()
            reportPercent()
        }

        private func centerImage() {
            guard let scrollView, let imageView else { return }
            let offsetX = max((scrollView.bounds.width - scrollView.contentSize.width) / 2, 0)
            let offsetY = max((scrollView.bounds.height - scrollView.contentSize.height) / 2, 0)
            imageView.center = CGPoint(
                x: scrollView.contentSize.width / 2 + offsetX,
                y: scrollView.contentSize.height / 2 + offsetY
            )
        }

        private func reportPercent() {
            guard let scrollView, fitScale > 0 else { return }
            onZoomPercent(Int((scrollView.zoomScale / fitScale * 100).rounded()))
        }
    }
}
