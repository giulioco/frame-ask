import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var frame: FrameConnection
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = Keychain.apiKey() ?? ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("sk-ant-...", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Link("Get a key at console.anthropic.com",
                         destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                } header: {
                    Text("Anthropic API key")
                } footer: {
                    Text("Stored only in this phone's keychain. Photos go straight from your phone to the Claude API.")
                }

                Section("Model") {
                    Picker("Model", selection: $app.model) {
                        ForEach(ClaudeClient.models) { model in
                            Text("\(model.name) · \(model.note)").tag(model.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section {
                    TextField("Question", text: $app.question, axis: .vertical)
                        .lineLimit(2...5)
                    Button("Reset to default") { app.question = ClaudeClient.defaultQuestion }
                } header: {
                    Text("Question asked on every tap")
                } footer: {
                    Text("For example: \"Translate any text into English\" or \"Estimate the calories in this food\".")
                }

                Section {
                    Toggle("Rotate photos upright", isOn: $app.rotatePhotos)
                } footer: {
                    Text("Turn this off if photos in History look sideways.")
                }

                Section {
                    Button("Forget these glasses", role: .destructive) { frame.forget() }
                } footer: {
                    Text("Glasses app v\(LuaApp.version). It replaces any other main.lua on the glasses.")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                Button("Done") {
                    Keychain.setAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
                    app.objectWillChange.send()
                    dismiss()
                }
            }
        }
    }
}
