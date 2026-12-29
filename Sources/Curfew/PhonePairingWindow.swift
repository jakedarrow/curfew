import Cocoa
import CoreImage.CIFilterBuiltins

/// Shows the code that pairs an iPhone with this Mac.
@MainActor
public final class PhonePairingWindow: NSObject {
    public static let shared = PhonePairingWindow()
    private var window: NSWindow?
    private var link = ""

    public func present(link: String) {
        self.link = link
        window?.close()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 520), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Curfew · Pair iPhone"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.07, blue: 0.15, alpha: 1)

        func label(_ text: String, size: CGFloat, bold: Bool = false) -> NSTextField {
            let view = NSTextField(wrappingLabelWithString: text)
            view.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
            view.textColor = .white
            view.preferredMaxLayoutWidth = 364
            return view
        }
        let code = NSImageView(image: Self.qrCode(for: link))
        code.setAccessibilityLabel("Pairing code")
        code.widthAnchor.constraint(equalToConstant: 220).isActive = true
        code.heightAnchor.constraint(equalToConstant: 220).isActive = true

        let copy = NSButton(title: "Copy Link", target: self, action: #selector(copyLink))
        let forget = NSButton(title: "Forget iPhone", target: self, action: #selector(forgetPhone))
        let buttons = NSStackView(views: [copy, forget])
        buttons.spacing = 12

        let stack = NSStackView(views: [
            label("Pair your iPhone", size: 22, bold: true),
            label("Scan this with your iPhone's Camera. Your iPhone can then ask this Mac for one more open when an app's daily limit is used up.", size: 13),
            code,
            buttons,
            label("Keep this code private. Requests stay on your Wi-Fi, encrypted, and are reviewed by the AI model on this Mac. Curfew has to be running.", size: 12)
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -24)
        ])
        self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public var windowNumber: Int? { window?.windowNumber }

    private static func qrCode(for text: String) -> NSImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return NSImage() }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    @objc private func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }

    @objc private func forgetPhone() {
        PhoneRequestServer.shared.unpair()
        window?.close()
    }
}

extension PhoneRequestServer {
    public static let shared = PhoneRequestServer(
        secretURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Curfew/phone-pairing"),
        review: { await IntentArbitrator.shared.evaluateExtraOpen(request: $0) }
    )
}
