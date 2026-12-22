import SwiftUI

package extension Color {
    static let pine = Color(nsColor: NSColor(name: nil) { mode in
        #if DEBUG
        mode.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.79, green: 0.65, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.40, green: 0.23, blue: 0.68, alpha: 1)
        #else
        mode.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.35, green: 0.84, blue: 0.75, alpha: 1)
            : NSColor(srgbRed: 0.025, green: 0.41, blue: 0.36, alpha: 1)
        #endif
    })
    static let canvas = Color(nsColor: .controlBackgroundColor)
    static let rail = Color(nsColor: .windowBackgroundColor)
    static let hairline = Color.primary.opacity(0.1)
    #if DEBUG
    static let buttonFill = Color(red: 0.45, green: 0.26, blue: 0.73)
    #else
    static let buttonFill = Color(red: 0.025, green: 0.42, blue: 0.37)
    #endif
}

package struct ActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = true
    package init(primary: Bool = true) { self.primary = primary }

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(primary ? Color.white : .primary)
            .padding(.horizontal, 14).frame(height: 33)
            .background(primary ? Color.buttonFill : Color.primary.opacity(0.06), in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
            .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.7 : 1)
    }
}

package struct KeyHint: View {
    let keys: String
    package init(_ keys: String) { self.keys = keys }
    package var body: some View {
        Text(keys).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 5).frame(minHeight: 18)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 4))
    }
}

package struct FolderArt: View {
    let size: CGFloat
    package init(size: CGFloat) { self.size = size }
    package var body: some View {
        #if DEBUG
        let back = Color(red: 0.33, green: 0.16, blue: 0.57)
        let front = [Color(red: 0.63, green: 0.43, blue: 0.91), Color(red: 0.43, green: 0.23, blue: 0.73)]
        #else
        let back = Color(red: 0.04, green: 0.37, blue: 0.33)
        let front = [Color(red: 0.22, green: 0.76, blue: 0.66), Color(red: 0.03, green: 0.56, blue: 0.49)]
        #endif
        ZStack {
            RoundedRectangle(cornerRadius: 11).fill(back)
                .frame(width: 94, height: 61).offset(y: 9)
            RoundedRectangle(cornerRadius: 8).fill(back)
                .frame(width: 43, height: 25).offset(x: -25.5, y: -18)
            paper(Color(red: 1, green: 0.77, blue: 0.38)).rotationEffect(.degrees(-10)).offset(x: -9, y: -8)
            paper(.white).rotationEffect(.degrees(8)).offset(x: 7, y: -5)
            RoundedRectangle(cornerRadius: 10)
                .fill(LinearGradient(colors: front, startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.22), lineWidth: 1))
                .frame(width: 100, height: 51).offset(y: 15)
            Image(systemName: "arrow.right").font(.system(size: 27, weight: .bold))
                .foregroundStyle(.white).offset(y: 15)
        }
        .frame(width: 110, height: 110).scaleEffect(size / 110).frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func paper(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 6).fill(color)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().frame(width: 25, height: 4)
                    Capsule().frame(width: 36, height: 3)
                }.foregroundStyle(Color.buttonFill.opacity(0.24)).padding(9)
            }
            .frame(width: 58, height: 70).shadow(color: .black.opacity(0.10), radius: 2, y: 1)
    }
}

package struct EmptyPane<Actions: View>: View {
    let symbol: String?
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    package init(symbol: String?, title: String, message: String, @ViewBuilder actions: @escaping () -> Actions) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actions = actions
    }
    package var body: some View {
        VStack(spacing: 11) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.pine).frame(width: 64, height: 64)
                    .background(Color.pine.opacity(0.09), in: .circle).padding(.bottom, 5)
            } else {
                FolderArt(size: 106).shadow(color: .black.opacity(0.08), radius: 6, y: 6).padding(.bottom, 7)
            }
            Text(title).font(.system(size: symbol == nil ? 25 : 20, weight: .semibold))
            Text(message).font(.system(size: 14)).lineSpacing(3).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { actions() }.padding(.top, 9)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

package struct Banner: View {
    package init(notice: Notice, close: (() -> Void)? = nil) {
        self.notice = notice
        self.close = close
    }
    let notice: Notice
    var close: (() -> Void)?
    package var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: notice.error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.error ? Color.orange : .pine)
            Text(notice.text).font(.callout).textSelection(.enabled)
            Spacer()
            if let close {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
        }.padding(12).background((notice.error ? Color.orange : .pine).opacity(0.10), in: .rect(cornerRadius: 9))
    }
}

package struct Notice: Equatable {
    package let text: String
    package let error: Bool
    package init(text: String, error: Bool) {
        self.text = text
        self.error = error
    }
}
