// The Settings window: the defaults keys from the README's "설정 한눈에 보기", plus the bar's own
// two. The API key is never shown, edited, stored or logged here: it lives in the Keychain.
#if os(macOS)
import SwiftUI
import SkydiveKit

/// The defaults the app reads and the Settings window writes: the same store `LocalSettings.value`
/// reads. Inside the bundle the domain is the app's own bundle id, so that is `.standard`
/// (`UserDefaults(suiteName:)` refuses the running app's id); unbundled (`swift run`) it is the
/// domain's suite, as for the CLI.
enum AppDefaults {
    nonisolated(unsafe) static let store: UserDefaults =
        Bundle.main.bundleIdentifier == LocalSettings.defaultsDomain
            ? .standard
            : (UserDefaults(suiteName: LocalSettings.defaultsDomain) ?? .standard)
}

struct SettingsView: View {
    static let setupURL = URL(string: "https://github.com/falcons-eyes/open-skydive#readme")!

    @AppStorage("BarPlacement", store: AppDefaults.store) private var barPlacement = "bottom"
    @AppStorage("BarShowWhenIdle", store: AppDefaults.store) private var barShowWhenIdle = true

    @AppStorage("LLMBaseURL", store: AppDefaults.store) private var llmBaseURL = ""
    @AppStorage("LLMModel", store: AppDefaults.store) private var llmModel = ""
    @AppStorage("LLMAPI", store: AppDefaults.store) private var llmAPI = ""
    @AppStorage("ReasoningEffort", store: AppDefaults.store) private var reasoningEffort = ""
    @AppStorage("SSHHost", store: AppDefaults.store) private var sshHost = ""
    @AppStorage("SSHForward", store: AppDefaults.store) private var sshForward = ""
    @AppStorage("KeychainService", store: AppDefaults.store) private var keychainService = ""
    @AppStorage("KeychainAccount", store: AppDefaults.store) private var keychainAccount = ""

    @AppStorage("SendScreenshot", store: AppDefaults.store) private var sendScreenshot = false
    @AppStorage("SilenceTimeout", store: AppDefaults.store) private var silenceTimeout = 0.7
    @AppStorage("Vision", store: AppDefaults.store) private var vision = true
    @AppStorage("UseSystemCursor", store: AppDefaults.store) private var useSystemCursor = false

    var body: some View {
        Form {
            Section {
                Picker("바 위치", selection: $barPlacement) {
                    Text("아래").tag("bottom")
                    Text("위").tag("top")
                }
                Toggle("Show bar when idle", isOn: $barShowWhenIdle)
            }

            Section {
                field("LLM base URL", $llmBaseURL, placeholder: "http://127.0.0.1:30590/v1", env: "SKYDIVE_LLM_BASE_URL")
                field("LLM model", $llmModel, placeholder: "qwen4-35b-a3b", env: "SKYDIVE_LLM_MODEL")
                field("LLM API", $llmAPI, placeholder: "openai", env: "SKYDIVE_LLM_API")
                field("Reasoning effort", $reasoningEffort, placeholder: "low", env: "SKYDIVE_REASONING_EFFORT")
                field("SSH host", $sshHost, placeholder: "없음 (터널 안 씀)", env: "SKYDIVE_SSH_HOST")
                field("SSH forward", $sshForward, placeholder: "없음 (터널 안 씀)", env: "SKYDIVE_SSH_FORWARD")
                field("Keychain service", $keychainService, placeholder: "open-skydive", env: "SKYDIVE_KEYCHAIN_SERVICE")
                field("Keychain account", $keychainAccount, placeholder: "llm-api-key", env: "SKYDIVE_KEYCHAIN_ACCOUNT")
                HStack {
                    Text("API 키는 키체인에 있어요 (위 서비스·계정).")
                    Spacer()
                    Link("설정 방법", destination: Self.setupURL)
                }
            } footer: {
                Text("새 대화부터 적용돼요. SSH host나 forward를 바꾸면 이미 열린 터널이 닫힌 뒤에 적용돼요.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                toggle("Send screenshots", $sendScreenshot, env: "SKYDIVE_SEND_SCREENSHOT")
                Toggle("화면을 보고 조작 (Blender처럼 읽을 수 없는 앱)", isOn: $vision)
                LabeledContent("말이 끝났다고 볼 침묵") {
                    Stepper(String(format: "%.1f초", silenceTimeout), value: $silenceTimeout, in: 0.4...2, step: 0.1)
                }
                toggle("Use system cursor", $useSystemCursor, env: "SKYDIVE_SYSTEM_CURSOR")
            } footer: {
                Text("앱을 다시 열면 적용돼요").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
    }

    /// A text setting. Empty means the default, shown as the placeholder.
    @ViewBuilder
    private func field(_ title: String, _ value: Binding<String>, placeholder: String, env: String) -> some View {
        let overridden = Self.overridden(env)
        VStack(alignment: .leading, spacing: 2) {
            TextField(title, text: value, prompt: Text(placeholder))
                .autocorrectionDisabled()
                .disabled(overridden)
            if overridden { EnvNote(env: env) }
        }
    }

    @ViewBuilder
    private func toggle(_ title: String, _ value: Binding<Bool>, env: String) -> some View {
        let overridden = Self.overridden(env)
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: value).disabled(overridden)
            if overridden { EnvNote(env: env) }
        }
    }

    /// Whether the app takes this setting from its environment instead of the defaults: only for
    /// a variable in `HUDModel.appEnvironment`, the environment the app resolves its settings
    /// with (empty on purpose: the app trusts only its own defaults).
    private static func overridden(_ env: String) -> Bool {
        guard let v = HUDModel.appEnvironment[env] else { return false }
        return !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private struct EnvNote: View {
    let env: String

    var body: some View {
        Text("환경변수 \(env) 가 우선해요").font(.caption).foregroundStyle(.secondary)
    }
}
#endif
