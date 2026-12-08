import SwiftUI

struct ModelPickerSheet: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var showAddCustom = false
    @State private var customId = ""
    @State private var customName = ""
    @State private var customProvider = "Custom Proxy"
    @State private var customEndpoint = "http://127.0.0.1:8080/v1"

    private var filteredModels: [ModelDescriptor] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.models }
        return store.models.filter {
            $0.displayName.lowercased().contains(q)
            || $0.id.lowercased().contains(q)
            || $0.providerLabel.lowercased().contains(q)
        }
    }

    private var customModels: [ModelDescriptor] {
        filteredModels.filter { $0.isCustom }
    }

    private var builtinModels: [ModelDescriptor] {
        filteredModels.filter { !$0.isCustom }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14))
                            .foregroundStyle(OLEDTheme.textMuted)
                        TextField("Search host & Cursor models", text: $searchText)
                            .font(.system(size: 15))
                            .foregroundStyle(OLEDTheme.textPrimary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(OLEDTheme.surfaceElevated)
                    .clipShape(Capsule())

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            ForEach(CursorMode.allCases) { mode in
                                let active = store.selectedMode == mode
                                Button {
                                    store.updateActiveSessionMode(mode)
                                    store.haptic(.light)
                                } label: {
                                    Label(mode.label, systemImage: mode.iconName)
                                        .font(.system(size: 12, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .foregroundStyle(active ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                                        .background(active ? store.accentColor : OLEDTheme.surfaceElevated)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 6) {
                            ForEach(ReasoningEffort.allCases) { effort in
                                let active = store.selectedEffort == effort
                                Button {
                                    store.updateActiveSessionEffort(effort)
                                    store.haptic(.light)
                                } label: {
                                    Text(effort.label)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .foregroundStyle(active ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                                        .background(active ? OLEDTheme.textPrimary : OLEDTheme.surfaceElevated)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !customModels.isEmpty {
                        sectionHeader("HOST CUSTOM MODELS & PROXIES")
                        VStack(spacing: 8) {
                            ForEach(customModels) { model in
                                modelRow(model)
                            }
                        }
                    }

                    if !builtinModels.isEmpty {
                        sectionHeader("CURSOR BUILT-IN MODELS")
                        VStack(spacing: 8) {
                            ForEach(builtinModels) { model in
                                modelRow(model)
                            }
                        }
                    }

                    DisclosureGroup(isExpanded: $showAddCustom) {
                        VStack(spacing: 10) {
                            darkField("Model ID (e.g. Gemini2API/gemini-4-neon)", text: $customId)
                            darkField("Display Name", text: $customName)
                            darkField("Provider Label", text: $customProvider)
                            darkField("OpenAI-Compatible Base URL", text: $customEndpoint)
                            Button {
                                store.addCustomModel(id: customId, name: customName, providerLabel: customProvider, endpoint: customEndpoint)
                                customId = ""
                                customName = ""
                                showAddCustom = false
                                dismiss()
                            } label: {
                                Text("Add & Select Model")
                                    .font(.system(size: 14, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .foregroundStyle(OLEDTheme.pitchBlack)
                                    .background(store.accentColor)
                                    .clipShape(Capsule())
                            }
                            .disabled(customId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .padding(.top, 10)
                    } label: {
                        Label("Add Custom Model / Local Proxy", systemImage: "plus.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(store.accentColor)
                    }
                    .padding(14)
                    .background(OLEDTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(16)
            }
            .background(OLEDTheme.surface.ignoresSafeArea())
            .navigationTitle("Select Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(store.accentColor)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(OLEDTheme.textMuted)
            .padding(.horizontal, 4)
    }

    private func modelRow(_ model: ModelDescriptor) -> some View {
        let isSelected = model.id == store.selectedModelId
        return Button {
            store.updateActiveSessionModel(model.id)
            store.haptic(.light)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.displayName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                        if model.isCustom {
                            Text("CUSTOM")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(store.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(store.accentColor.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }
                    Text("\(model.providerLabel) · \(model.contextWindow / 1000)k ctx")
                        .font(.system(size: 12))
                        .foregroundStyle(OLEDTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    store.togglePinModel(model.id)
                } label: {
                    Image(systemName: model.isPinned == true ? "star.fill" : "star")
                        .font(.system(size: 14))
                        .foregroundStyle(model.isPinned == true ? OLEDTheme.signalAmber : OLEDTheme.textMuted)
                }
                .buttonStyle(.plain)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(store.accentColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(isSelected ? OLEDTheme.userBubble : OLEDTheme.surfaceElevated.opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(isSelected ? store.accentColor.opacity(0.55) : OLEDTheme.subtleStroke, lineWidth: 0.9)
            )
        }
        .buttonStyle(.plain)
    }

    private func darkField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.system(size: 14))
            .foregroundStyle(OLEDTheme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(OLEDTheme.pitchBlack)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}
