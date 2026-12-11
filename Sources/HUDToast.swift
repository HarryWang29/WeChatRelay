import AppKit
import Foundation

struct HUDAction {
    let title: String
    let handler: () -> Void
}

final class HUDToastController {
    static let shared = HUDToastController()

    private var panel: NSPanel?
    private var dismissTimer: Timer?
    private var actionHandlers: [Int: () -> Void] = [:]

    func show(
        title: String,
        subtitle: String,
        accentColor: NSColor,
        actions: [HUDAction],
        duration: TimeInterval = 7.0
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.dismissTimer?.invalidate()
            self.panel?.close()
            self.actionHandlers.removeAll()

            let width: CGFloat = 390
            let hasActions = !actions.isEmpty
            let height: CGFloat = hasActions ? 102 : 70

            let screen = NSScreen.main ?? NSScreen.screens.first
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let frame = NSRect(
                x: visible.maxX - width - 18,
                y: visible.maxY - height - 18,
                width: width,
                height: height
            )

            let panel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isMovableByWindowBackground = true

            let visual = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
            visual.material = .hudWindow
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = 14
            visual.layer?.masksToBounds = true
            visual.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
            visual.layer?.borderWidth = 1

            // Left accent bar
            let accent = NSView(frame: NSRect(x: 0, y: 12, width: 4, height: height - 24))
            accent.wantsLayer = true
            accent.layer?.backgroundColor = accentColor.cgColor
            accent.layer?.cornerRadius = 2
            visual.addSubview(accent)

            // Close button
            let closeBtn = NSButton(frame: NSRect(x: width - 28, y: height - 28, width: 20, height: 20))
            closeBtn.title = "×"
            closeBtn.isBordered = false
            closeBtn.font = NSFont.systemFont(ofSize: 15, weight: .medium)
            closeBtn.contentTintColor = .secondaryLabelColor
            closeBtn.target = self
            closeBtn.action = #selector(self.closeClicked)
            visual.addSubview(closeBtn)

            // Title
            let titleLabel = NSTextField(labelWithString: title)
            titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
            titleLabel.textColor = .labelColor
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.frame = NSRect(x: 16, y: height - 30, width: width - 48, height: 20)
            visual.addSubview(titleLabel)

            // Subtitle
            let subLabel = NSTextField(labelWithString: subtitle)
            subLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            subLabel.textColor = .secondaryLabelColor
            subLabel.lineBreakMode = .byTruncatingMiddle
            subLabel.frame = NSRect(x: 16, y: height - 50, width: width - 32, height: 18)
            visual.addSubview(subLabel)

            // Action buttons
            if hasActions {
                var xOffset: CGFloat = 16
                for (index, act) in actions.enumerated() {
                    let btn = NSButton(title: act.title, target: self, action: #selector(self.actionClicked(_:)))
                    btn.tag = index
                    btn.bezelStyle = .rounded
                    btn.controlSize = .small
                    btn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
                    btn.sizeToFit()
                    let bw = max(68, btn.frame.width + 6)
                    btn.frame = NSRect(x: xOffset, y: 14, width: bw, height: 24)
                    visual.addSubview(btn)
                    self.actionHandlers[index] = act.handler
                    xOffset += bw + 8
                }
            }

            panel.contentView = visual
            panel.alphaValue = 0
            panel.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 1
            }

            self.panel = panel
            self.dismissTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
                self?.dismiss()
            }
        }
    }

    @objc private func actionClicked(_ sender: NSButton) {
        actionHandlers[sender.tag]?()
    }

    @objc private func closeClicked() {
        dismiss()
    }

    func dismiss() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.close()
            if self.panel === panel {
                self.panel = nil
            }
        })
    }
}
