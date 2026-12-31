import SwiftUI

/// The left side of the Settings panes kept per account (Vacation, Snooze, Office Hours):
/// every account, with how that pane's setting stands for it under its name, so they can be
/// seen at once; the chosen one is edited beside the list. `footer` sits under the list (the
/// "same for all accounts" choice).
struct AccountStatusList<Footer: View>: View {
    typealias Status = AccountStatus

    let accounts: [AccountSettings]
    let selected: UUID
    var showsDots = true
    var height: CGFloat = 470
    let status: (AccountSettings) -> Status
    let onSelect: (UUID) -> Void
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // One stop: ↑ ↓ choose the account, then Tab goes on to its settings.
            RetroList(id: "accountStatus", items: accounts, chosen: selected, choose: { onSelect($0) },
                      minHeight: height - (Footer.self != EmptyView.self ? 40 : 0)) { account in
                let status = status(account)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.label)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if showsDots {
                            Circle()
                                .fill(status.color ?? Color.clear)
                                .overlay(Circle().stroke(status.color == nil ? Color.secondary : Color.clear, lineWidth: 1))
                                .frame(width: 7, height: 7)
                        }
                        Text(status.text)
                            .lineLimit(2)
                    }
                    .font(Brand.mono(.caption))
                    .opacity(0.75)
                }
                .accessibilityElement(children: .combine)
            }
            if Footer.self != EmptyView.self {
                footer
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 240)
    }
}

/// One account's line in an AccountStatusList.
struct AccountStatus {
    var text: String
    /// The dot before the text: a color when on, an empty circle when off, none without dots.
    var color: Color? = nil
}

extension AccountStatusList where Footer == EmptyView {
    init(accounts: [AccountSettings], selected: UUID, showsDots: Bool = true, height: CGFloat = 470,
         status: @escaping (AccountSettings) -> Status, onSelect: @escaping (UUID) -> Void) {
        self.init(accounts: accounts, selected: selected, showsDots: showsDots, height: height,
                  status: status, onSelect: onSelect, footer: { EmptyView() })
    }
}
