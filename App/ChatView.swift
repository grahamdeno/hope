import SwiftUI
import SwiftData

/// The one chat.
struct ChatView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Query(filter: #Predicate<ChatMessage> { $0.isSetup == false }, sort: \ChatMessage.createdAt)
    private var messages: [ChatMessage]
    @Query private var relationships: [Relationship]
    @State private var draft = ""
    @State private var editing: ChatMessage?
    @State private var editText = ""
    @State private var showSettings = false
    @FocusState private var focused: Bool

    private var herName: String {
        let name = relationships.first?.profile.herName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Hope" : name
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(messages) { message in
                                MessageBubble(text: message.text, role: message.role, isStreaming: chat.streamingID == message.id)
                                    .id(message.id)
                                    .contextMenu {
                                        Button("Edit", systemImage: "pencil") {
                                            editText = message.text
                                            editing = message
                                        }
                                        Button("Delete", systemImage: "trash", role: .destructive) {
                                            chat.delete(message, context: context)
                                        }
                                    }
                            }
                            if canRegenerate {
                                Button {
                                    chat.regenerate(context: context, modelStore: modelStore, settings: settings)
                                } label: {
                                    Label("Regenerate", systemImage: "arrow.clockwise")
                                        .font(.footnote)
                                }
                                .buttonStyle(.bordered)
                                .tint(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding()
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: messages.last?.text) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                if let error = chat.errorText {
                    Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal)
                }
                if chat.isLoadingModel {
                    ProgressView("Waking her up…").font(.footnote).padding(.bottom, 4)
                }
                Composer(text: $draft, focused: $focused, isGenerating: chat.isGenerating, onSend: {
                    chat.send(draft, context: context, modelStore: modelStore, settings: settings)
                    draft = ""
                }, onStop: { chat.stop() })
            }
            .navigationTitle(herName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(item: $editing) { message in
                NavigationStack {
                    TextEditor(text: $editText)
                        .padding()
                        .navigationTitle("Edit message")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") {
                                    chat.edit(message, to: editText, context: context)
                                    editing = nil
                                }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
            .task {
                _ = await chat.ensureLoaded(modelStore: modelStore, settings: settings)
            }
        }
    }

    private var canRegenerate: Bool {
        !chat.isGenerating && messages.last?.role == .assistant
    }
}
