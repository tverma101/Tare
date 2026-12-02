import SwiftUI
import TranscriberCore

struct SettingsView: View {
    @ObservedObject var store: TranscriptionStore
    @State private var freeLLMAPIKey = ""

    var body: some View {
        Form {
            Section("Recognition") {
                RecognitionSettingsView(store: store)
            }

            Section("Output") {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Output location", systemImage: "folder")
                        .font(.subheadline.weight(.semibold))

                    Text(store.outputDirectory.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)

                    HStack {
                        Button {
                            store.revealOutputDirectory()
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                        }

                        Button("Choose...") {
                            store.presentOutputDirectoryPicker()
                        }
                    }
                }

                Toggle("Create Batch Folder", isOn: $store.createBatchFolder)
                Toggle("Embed Captions or Lyrics in Media", isOn: $store.attachCaptionedVideoToSource)

                Toggle("Save Plain Transcript", isOn: Binding(
                    get: { store.savesTextTranscript },
                    set: { store.setTextTranscriptEnabled($0) }
                ))

                Toggle("Save Timestamped Transcript", isOn: Binding(
                    get: { store.savesTimestampedTranscript },
                    set: { store.setTimestampedTranscriptEnabled($0) }
                ))
            }

            Section("Transcript names") {
                Toggle("Use smart transcript names", isOn: $store.smartTranscriptNamingEnabled)

                Text("Tare asks FreeLLMAPI to name the transcript file from a short excerpt during export. If unavailable, Tare uses the source filename.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                SecureField("FreeLLMAPI unified key", text: $freeLLMAPIKey)

                HStack {
                    Button("Save Key") {
                        store.saveFreeLLMAPIKey(freeLLMAPIKey)
                        freeLLMAPIKey = ""
                    }
                    .disabled(freeLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if store.freeLLMAPIKeyConfigured {
                        Button("Remove Key", role: .destructive) {
                            store.removeFreeLLMAPIKey()
                        }
                    }

                    Spacer()

                    Button("Open FreeLLMAPI") {
                        store.openFreeLLMAPI()
                    }
                }

                Text(store.freeLLMAPIStatusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

        }
        .padding()
    }
}
