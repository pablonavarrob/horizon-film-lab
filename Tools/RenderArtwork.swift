import AppKit
import SwiftUI

/// Optional artwork export. Compile with Chrome.swift and HorizonMark.swift.
/// The app itself draws the wordmark directly at the size of each header.
@main @MainActor
struct RenderArtwork {
    static func main() throws {
        try save(DockIcon(), as: "icon-1024")
        try save(HorizonMark(size: 150).padding(16), as: "logo", scale: 2)
        try save(Banner(), as: "icon-readme")
    }

    private static func save(_ view: some View, as name: String, scale: CGFloat = 1) throws {
        let destination = URL(fileURLWithPath: "Resources").appendingPathComponent(name + ".png")
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: destination, options: .atomic)
    }
}

private struct DockIcon: View {
    var body: some View {
        let base = RoundedRectangle(cornerRadius: 185, style: .continuous)
        let teal = LinearGradient(colors: [FUI.hex(0x099698), FUI.hex(0x02676C), FUI.hex(0x073D42)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        let silver = LinearGradient(colors: [FUI.hex(0xA3A9A8), .white, FUI.hex(0xBBC4C4),
                                             FUI.hex(0xFAFBFA), FUI.hex(0x929896)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
        ZStack {
            base.fill(.black.opacity(0.25)).blur(radius: 19).offset(y: 18)
            base.fill(teal)
                .overlay(base.strokeBorder(.black.opacity(0.25), lineWidth: 2))
                .overlay(base.strokeBorder(LinearGradient(
                    colors: [.white.opacity(0.40), .white.opacity(0.06), .black.opacity(0.1)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 6).padding(3))
            RoundedRectangle(cornerRadius: 169, style: .continuous)
                .strokeBorder(silver, lineWidth: 23).padding(10)
            RoundedRectangle(cornerRadius: 160, style: .continuous)
                .strokeBorder(FUI.deepTeal.opacity(0.8), lineWidth: 3).padding(33)
            RegistrationStripes()
                .frame(width: 499, height: 464)
                .shadow(color: .black.opacity(0.19), radius: 7, y: 7)
        }
        .frame(width: 824, height: 824)
        .frame(width: 1024, height: 1024)
    }
}

private struct Banner: View {
    var body: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [FUI.hex(0x098588), FUI.hex(0x07686D), FUI.hex(0x083F43)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            FilmRibbon()
                .frame(width: 610, height: 336)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .mask(LinearGradient(colors: [.clear, .white], startPoint: .init(x: 0.45, y: 0.5),
                                     endPoint: .init(x: 0.62, y: 0.5)))
            HorizonMark(size: 92).padding(.leading, 82)
        }
        .frame(width: 1200, height: 270)
        .clipped()
    }
}
