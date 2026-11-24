import SwiftUI
import VisoSwapCore

struct LoginsCard: View {
    @Environment(LauncherModel.self) private var model
    @Binding var loginTarget: String?

    var body: some View {
        Card("Logins") {
            if let checks = model.checks {
                ForEach(LauncherModel.targets, id: \.self) { target in
                    ForEach(checks.targets[target]?.checks ?? []) { check in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: check.isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(check.isOK ? .vsGood : .vsBad)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(check.service.capitalized).font(.footnote)
                                Text(check.detail).font(.caption).foregroundStyle(.vsMuted)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(check.isOK ? "OK" : "Needs attention")
                            Spacer(minLength: 0)
                            if !check.isOK, Self.loginIDs.contains(check.id) {
                                Button("Log in") { Task { await model.login(target); loginTarget = target } }
                                    .buttonStyle(.bordered).controlSize(.large)
                            }
                        }
                        .accessibilityElement(children: .contain)
                    }
                }
            } else {
                Text("Checking logins...").font(.footnote).foregroundStyle(.vsMuted)
            }
        }
    }

    static let loginIDs: Set<String> = ["kaggle.auth", "colab.login"]
}
