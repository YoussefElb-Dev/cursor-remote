import SwiftUI

struct ModelCatalogSheet: View {
    @EnvironmentObject var store: PocketIDEStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var showAddCustomModel = false

    private let efforts = ["minimal", "low", "medium", "high", "max"]

    private var filteredModels: [ModelInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.models }
        return store.models.filter {
            $0.displayName.lowercased().contains(q)
                || $0.id.lowercased().contains(q)
                || ($0.providerLabel ?? "").lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    // Search field
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13.5))
                            .foregroundStyle(PocketTheme.textTertiary)
                        TextField("Search models or providers", text: $searchText)
                            .font(PocketTheme.sans(14.5))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(PocketTheme.surface)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(PocketTheme.border, lineWidth: 0.75))

                    // Reasoning effort pill selector
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Reasoning effort")
                            .font(PocketTheme.sans(12.5, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                            .padding(.leading, 4)

                        HStack(spacing: 6) {
                            ForEach(efforts, id: \.self) { effort in
                                let active = store.selectedReasoningEffort == effort
                                Button {
                                    PocketHaptics.light()
                                    store.selectedReasoningEffort = effort
                                } label: {
                                    Text(effort.capitalized)
                                        .font(PocketTheme.sans(12, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? PocketTheme.inkButtonFg : PocketTheme.textSecondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(active ? PocketTheme.inkButtonBg : PocketTheme.surface)
                                        .clipShape(Capsule())
                                        .overlay(
                                            Capsule()
                                                .stroke(active ? .clear : PocketTheme.border, lineWidth: 0.75)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Models list card
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Models (\(filteredModels.count))")
                            .font(PocketTheme.sans(12.5, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(filteredModels.enumerated()), id: \.element.id) { idx, model in
                                let isSelected = store.selectedModelId == model.id
                                HStack(spacing: 12) {
                                    Button {
                                        store.setModel(model.id, reasoningEffort: store.selectedReasoningEffort)
                                        PocketHaptics.light()
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                HStack(spacing: 6) {
                                                    Text(model.displayName)
                                                        .font(PocketTheme.sans(15, weight: isSelected ? .semibold : .medium))
                                                        .foregroundStyle(PocketTheme.textPrimary)
                                                    if model.isCustom == true {
                                                        Text("CUSTOM")
                                                            .font(PocketTheme.mono(9, weight: .semibold))
                                                            .foregroundStyle(PocketTheme.accent)
                                                            .padding(.horizontal, 6)
                                                            .padding(.vertical, 2)
                                                            .background(PocketTheme.accentSoft)
                                                            .clipShape(Capsule())
                                                    }
                                                }
                                                HStack(spacing: 6) {
                                                    Text(model.providerLabel ?? model.provider ?? "Cursor")
                                                    Text("·")
                                                    Text(model.formattedContext)
                                                        .font(PocketTheme.mono(10.5))
                                                    if let cost = model.costLabel, !cost.isEmpty {
                                                        Text("·")
                                                        Text(cost)
                                                            .font(PocketTheme.mono(10.5))
                                                            .foregroundStyle(PocketTheme.emerald)
                                                    }
                                                }
                                                .font(PocketTheme.sans(12))
                                                .foregroundStyle(PocketTheme.textTertiary)

                                                if let endpoint = model.endpoint, !endpoint.isEmpty {
                                                    Text(endpoint)
                                                        .font(PocketTheme.mono(10.5))
                                                        .foregroundStyle(PocketTheme.textTertiary)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer()
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(PocketTheme.accent)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)

                                    if model.isCustom == true {
                                        Button {
                                            store.deleteCustomModel(modelId: model.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 13))
                                                .foregroundStyle(PocketTheme.textTertiary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)

                                if idx < filteredModels.count - 1 {
                                    Divider()
                                        .overlay(PocketTheme.border)
                                        .padding(.leading, 16)
                                }
                            }
                        }
                        .paperCard(cornerRadius: 20)
                    }
                }
                .padding(20)
            }
            .background(PocketTheme.canvas)
            .toolbarBackground(PocketTheme.canvas, for: .navigationBar)
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        store.refreshModelsFromBridge()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(PocketTheme.textSecondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddCustomModel = true
                    } label: {
                        Image(systemName: "plus")
                            .foregroundStyle(PocketTheme.accent)
                    }
                }
            }
            .sheet(isPresented: $showAddCustomModel) {
                AddCustomModelSheet()
                    .environmentObject(store)
            }
        }
    }
}

struct AddCustomModelSheet: View {
    @EnvironmentObject var store: PocketIDEStore
    @Environment(\.dismiss) private var dismiss

    @State private var modelId: String = ""
    @State private var displayName: String = ""
    @State private var provider: String = "openai-compatible"
    @State private var providerLabel: String = "Custom OpenAI Proxy"
    @State private var endpoint: String = "http://127.0.0.1:10100/v1"
    @State private var apiKeyEnv: String = "OPENAI_API_KEY"
    @State private var contextK: Int = 200
    @State private var supportsReasoning: Bool = true
    @State private var supportsVision: Bool = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Identity")
                            .font(PocketTheme.sans(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                        styledField("Model ID (e.g. deepseek-coder-v3)", text: $modelId, mono: true)
                        styledField("Display Name", text: $displayName)
                        Picker("Provider", selection: $provider) {
                            Text("OpenAI-Compatible").tag("openai-compatible")
                            Text("Ollama Local").tag("ollama")
                            Text("Local Proxy").tag("local-proxy")
                            Text("Anthropic").tag("anthropic")
                        }
                        .tint(PocketTheme.accent)
                        styledField("Provider Label", text: $providerLabel)
                    }
                    .padding(16)
                    .paperCard(cornerRadius: 20)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Bridge endpoint & auth")
                            .font(PocketTheme.sans(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                        styledField("Base URL (e.g. http://127.0.0.1:11434/v1)", text: $endpoint, mono: true)
                        styledField("API Key Env Var on desktop (optional)", text: $apiKeyEnv, mono: true)
                        Text("Secret API keys remain on your desktop environment — never transmitted from your phone.")
                            .font(PocketTheme.sans(12))
                            .foregroundStyle(PocketTheme.textTertiary)
                            .lineSpacing(2)
                    }
                    .padding(16)
                    .paperCard(cornerRadius: 20)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Capabilities")
                            .font(PocketTheme.sans(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                        Stepper("Context Window: \(contextK)k", value: $contextK, in: 16...2000, step: 32)
                            .font(PocketTheme.sans(14.5))
                        Toggle("Supports Reasoning Effort", isOn: $supportsReasoning)
                            .font(PocketTheme.sans(14.5))
                            .tint(PocketTheme.accent)
                        Toggle("Supports Vision / Screenshots", isOn: $supportsVision)
                            .font(PocketTheme.sans(14.5))
                            .tint(PocketTheme.accent)
                    }
                    .padding(16)
                    .paperCard(cornerRadius: 20)
                }
                .padding(20)
            }
            .background(PocketTheme.canvas)
            .navigationTitle("Add Custom Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(PocketTheme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let cleanId = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
                        let model = ModelInfo(
                            id: cleanId,
                            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleanId : displayName,
                            speedLabel: "Custom",
                            contextWindow: UInt32(contextK * 1000),
                            costLabel: "BYOK",
                            supportsReasoningEffort: supportsReasoning,
                            provider: provider,
                            providerLabel: providerLabel,
                            endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
                            isCustom: true,
                            isPinned: true,
                            isEnabled: true,
                            supportedEfforts: supportsReasoning ? ["minimal", "low", "medium", "high"] : nil,
                            supportsVision: supportsVision,
                            source: "user-added"
                        )
                        store.upsertCustomModel(model, apiKeyEnv: apiKeyEnv.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(PocketTheme.accent)
                    .disabled(modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func styledField(_ placeholder: String, text: Binding<String>, mono: Bool = false) -> some View {
        TextField(placeholder, text: text)
            .font(mono ? PocketTheme.mono(13) : PocketTheme.sans(14.5))
            .textInputAutocapitalization(mono ? .never : .sentences)
            .autocorrectionDisabled(mono)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(PocketTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
