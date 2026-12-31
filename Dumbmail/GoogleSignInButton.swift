import SwiftUI

/// "Sign in with Google", drawn the way Google's branding guidelines require of a button that
/// starts its sign-in (developers.google.com/identity/branding-guidelines): the standard "G"
/// (cut unchanged from Google's signin-assets.zip, the Assets catalog's GoogleG), Google Sans
/// Medium 14/20, rectangular, light theme in light mode and dark theme in dark mode. Takes the
/// Settings cursor like a RetroButton.
struct GoogleSignInButton: View {
    let action: () -> Void
    let id: String
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    init(id: String? = nil, file: String = #fileID, line: Int = #line, action: @escaping () -> Void) {
        self.action = action
        self.id = retroID(id, "google", file, line)
    }

    /// Google's fill, stroke, and text colors for the light and dark themes.
    private var fill: Color { scheme == .dark ? Color(hex: 0x131314) : .white }
    private var stroke: Color { scheme == .dark ? Color(hex: 0x8E918F) : Color(hex: 0x747775) }
    private var ink: Color { scheme == .dark ? Color(hex: 0xE3E3E3) : Color(hex: 0x1F1F1F) }

    var body: some View {
        HStack(spacing: 10) {
            Image("GoogleG")
                .resizable()
                .frame(width: 20, height: 20)
            Text("Sign in with Google")
                .font(.custom("GoogleSans-TextMedium", fixedSize: 14))
                .foregroundStyle(ink)
                .fixedSize()
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(height: 40)
        .background(fill, in: RoundedRectangle(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(stroke, lineWidth: 1) }
        .opacity(isEnabled ? 1 : 0.45)
        .modifier(RetroCursor(isOn: focus?.current == id))
        .contentShape(Rectangle())
        .onTapGesture { if isEnabled { action() } }
        .retroStop(id, handler: .init(activate: action))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Sign in with Google"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
