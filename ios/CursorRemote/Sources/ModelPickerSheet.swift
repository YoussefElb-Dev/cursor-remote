import SwiftUI

struct ModelPickerSheet: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var filter: String = "All"
    @State private var showAddCustom = false
    @State private var newModelId = ""
    @State private var newModelName = ""
    @State private var newProvider = "Local Proxy"
    @State private var newEndpoint = "http://127.0.0.1:10100/v1"

    private let filters = ["All", "Custom", "Pinned", "Vision"]

    private var filteredModels: [ModelDescriptor] {
        store.models.filter { m in
            let matchesSearch = searchText.isEmpty
                || m.displayName.localizedCaseInsensitiveContains(searchText)
                || m.id.localizedCaseInsensitiveContains(searchText)
                || m.providerLabel.localizedCaseInsensitiveContains(searchText)
            guard matchesSearch else { return false }
            switch filter {
            case "Custom": return m.isCustom
            case "Pinned": return m.isPinned == true
            case "Vision": return m.supportsVision
            default: return true
            }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        searchBar
                        filterStrip
                        reasoningEffortCard
                        if showAddCustom { addCustomModelCard }
                        modelListSection
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Host Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Refresh") {
                        store.syncAllFromHost()
                        store.showToast("Synced custom models from \(store.activeHost.hostName)")
                    }
                    .foregroundStyle(store.accentColor)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(OLEDTheme.textPrimary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(OLEDTheme.textSecondary)
            TextField("Search synced custom or built-in models...", text: $searchText)
                .foregroundStyle(OLEDTheme.textPrimary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button {
                withAnimation(.snappy) { showAddCustom.toggle() }
            } label: {
                Image(systemName: showAddCustom ? "xmark.circle.fill" : "plus.circle.fill")
                    .foregroundStyle(store.accentColor)
            }
        }
        .padding(12)
        .oledCard(cornerRadius: 14)
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { item in
                    Button {
                        filter = item
                    } label: {
                        Text(item)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(filter == item ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(filter == item ? store.accentColor : OLEDTheme.surface)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(filter == item ? Color.clear : OLEDTheme.hairline, lineWidth: 1))
                    }
                }
            }
        }
    }

    private var reasoningEffortCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("REASONING EFFORT")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OLEDTheme.textSecondary)
                Spacer()
                Toggle("Max Mode", isOn: $store.maxMode)
                    .labelsHidden()
                    .tint(store.accentColor)
                Text("Max")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(store.maxMode ? store.accentColor : OLEDTheme.textSecondary)
            }
            HStack(spacing: 6) {
                ForEach(ReasoningEffort.allCases) { effort in
                    Button {
                        store.selectedEffort = effort
                        store.haptic(.light)
                    } label: {
                        Text(effort.label)
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .foregroundStyle(store.selectedEffort == effort ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                            .background(store.selectedEffort == effort ? store.accentColor : OLEDTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .oledCard()
    }

    private var addCustomModelCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ADD CUSTOM HOST MODEL")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(store.accentColor)
            TextField("Model slug (e.g. Gemini2API/gemini-4-neon)", text: $newModelId)
                .textFieldStyle(.plain)
                .padding(10)
                .background(OLEDTheme.pitchBlack)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            TextField("Display Name", text: $newModelName)
                .textFieldStyle(.plain)
                .padding(10)
                .background(OLEDTheme.pitchBlack)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            TextField("Base URL (e.g. http://127.0.0.1:10100/v1)", text: $newEndpoint)
                .textFieldStyle(.plain)
                .padding(10)
                .background(OLEDTheme.pitchBlack)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Button {
                store.addCustomModel(id: newModelId, name: newModelName, providerLabel: newProvider, endpoint: newEndpoint)
                newModelId = ""
                newModelName = ""
                showAddCustom = false
            } label: {
                Text("Save & Select Custom Model")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .foregroundStyle(OLEDTheme.pitchBlack)
                    .background(store.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(14)
        .oledCard(borderColor: store.accentColor.opacity(0.45))
    }

    private var modelListSection: some View {
        VStack(spacing: 10) {
            ForEach(filteredModels) { model in
                let isSelected = store.selectedModelId == model.id
                Button {
                    store.selectedModelId = model.id
                    store.haptic(.medium)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(model.displayName)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                    .lineLimit(1)
                                if model.isCustom {
                                    Text("CUSTOM")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(OLEDTheme.pitchBlack)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(store.accentColor)
                                        .clipShape(Capsule())
                                }
                            }
                            HStack(spacing: 10) {
                                Text(model.providerLabel)
                                    .font(.system(size: 12))
                                    .foregroundStyle(OLEDTheme.textSecondary)
                                Text("\(model.contextWindow / 1000)K ctx")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textMuted)
                                if model.supportsVision {
                                    Image(systemName: "eye")
                                        .font(.system(size: 11))
                                        .foregroundStyle(OLEDTheme.textMuted)
                                }
                            }
                        }
                        Spacer()
                        Button {
                            store.togglePinModel(model.id)
                        } label: {
                            Image(systemName: model.isPinned == true ? "pin.fill" : "pin")
                                .font(.system(size: 13))
                                .foregroundStyle(model.isPinned == true ? store.accentColor : OLEDTheme.textMuted)
                                .padding(6)
                        }
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(store.accentColor)
                        }
                    }
                    .padding(14)
                    .oledCard(borderColor: isSelected ? store.accentColor : OLEDTheme.hairline)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
