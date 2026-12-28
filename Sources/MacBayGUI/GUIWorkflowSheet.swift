import SwiftUI

struct GUIWorkflowSheet: View {
    @ObservedObject var store: GUIStore
    @State private var reviewed = false
    @State private var acknowledgesRisks = false
    @State private var vendorFinished = false
    @State private var confirmsCacheRemoval = false
    @State private var confirmsXcodeRemoval = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let result = store.actionResult, !store.isExecutingAction {
                Label(result.title, systemImage: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2.weight(.semibold)).foregroundStyle(result.succeeded ? .green : .orange)
                GUIFittingScrollView(maxHeight: 340) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(result.messages.enumerated()), id: \.offset) { _, message in
                            Text(message).font(.callout).textSelection(.enabled)
                        }
                        ForEach(Array(Set(result.paths)).sorted(), id: \.self) { path in
                            GUIPathActions(path: path, demo: store.isDemo)
                        }
                        technicalDetails(rows: [], messages: result.technicalMessages)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Text(store.isFinalizingAction ? "Updating the app list and storage…" : "The app list and storage are up to date.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if result.canOpenRecovery {
                        Button("Open Recovery Center") {
                            store.dismissAction()
                            store.section = .recovery
                        }.guiButton().disabled(store.isFinalizingAction)
                    }
                    Button("Done") { store.dismissAction() }.guiButton(prominent: true).keyboardShortcut(.defaultAction)
                        .disabled(store.isFinalizingAction)
                }
            } else if let preview = store.actionPreview {
                HStack(alignment: .firstTextBaseline) {
                    GUIPageHeading(title: preview.detail.title, subtitle: preview.detail.subtitle)
                    GUIBadge(title: store.isDemo ? "Demo" : store.isExecutingAction ? "In Progress" : "Nothing changed yet", color: .blue)
                }
                GUIFittingScrollView(maxHeight: 280) {
                    VStack(alignment: .leading, spacing: 14) {
                        GUIPanel { rows(preview.detail.rows) }
                        ForEach(preview.detail.warnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        ForEach(Array(preview.detail.messages.enumerated()), id: \.offset) { _, message in
                            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        technicalDetails(rows: preview.detail.technicalRows, messages: preview.detail.technicalMessages)
                    }
                }
                if store.isExecutingAction {
                    VStack(alignment: .leading, spacing: 9) {
                        if let fraction = store.actionProgress.fraction { ProgressView(value: fraction) }
                        else { ProgressView().controlSize(.small) }
                        Text(store.actionProgress.message).font(.callout)
                        Text("Keep MacBay open and the drive connected until this finishes.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    if !preview.canExecute {
                        Label(preview.blockedReason ?? "Free enough space and review a new preview before continuing.", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    Toggle(preview.reviewStatement ?? "I checked the details above and want to make these changes.", isOn: $reviewed)
                    if preview.requiresVendorFinished {
                        Toggle("The app is updated and closed.", isOn: $vendorFinished)
                    }
                    if preview.requiresRiskAcknowledgment {
                        Toggle("I read the warnings and want to continue anyway.", isOn: $acknowledgesRisks)
                    }
                    if preview.requiresCacheRemovalConfirmation {
                        Toggle("Remove these selected caches permanently. Apps can recreate them.", isOn: $confirmsCacheRemoval)
                    }
                    if preview.requiresXcodeRemovalConfirmation {
                        Toggle("Permanently remove the selected build data, caches, or unavailable simulators.", isOn: $confirmsXcodeRemoval)
                    }
                    HStack {
                        Button("Cancel") { store.dismissAction() }.guiButton().keyboardShortcut(.cancelAction)
                        Spacer()
                        Button(store.isDemo ? "Simulate Action" : preview.confirmTitle) {
                            let confirmation = GUIActionConfirmation(previewID: preview.id, reviewed: reviewed,
                                acknowledgesRisks: acknowledgesRisks, vendorFinished: vendorFinished,
                                confirmsCacheRemoval: confirmsCacheRemoval, confirmsXcodeRemoval: confirmsXcodeRemoval)
                            Task { await store.confirmAction(confirmation) }
                        }
                        .guiButton(prominent: true).controlSize(.regular)
                        .disabled(!store.canConfirmAction || !preview.canExecute || !reviewed || (preview.requiresVendorFinished && !vendorFinished)
                                  || (preview.requiresRiskAcknowledgment && !acknowledgesRisks)
                                  || (preview.requiresCacheRemovalConfirmation && !confirmsCacheRemoval)
                                  || (preview.requiresXcodeRemovalConfirmation && !confirmsXcodeRemoval))
                    }
                }
            }
        }
        .font(.callout)
        .padding(20).frame(width: 560).fixedSize(horizontal: false, vertical: true)
        .background(GUISheetTerminationPolicy())
        .interactiveDismissDisabled(store.isExecutingAction || store.isFinalizingAction)
        .onExitCommand { store.dismissAction() }
        .onChange(of: store.actionPreview?.id) { _ in
            reviewed = false
            acknowledgesRisks = false
            vendorFinished = false
            confirmsCacheRemoval = false
            confirmsXcodeRemoval = false
        }
    }

    private func rows(_ rows: [GUIInfoRow]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 10) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.label).foregroundStyle(.secondary).frame(width: 145, alignment: .leading)
                    Text(row.value).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func technicalDetails(rows details: [GUIInfoRow], messages: [String]) -> some View {
        if !details.isEmpty || !messages.isEmpty {
            DisclosureGroup("Technical Details") {
                VStack(alignment: .leading, spacing: 10) {
                    if !details.isEmpty { rows(details) }
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                        Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.caption).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Takes the height of its content and scrolls only past `maxHeight`, so buttons stay on small screens.
private struct GUIFittingScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 1
    var body: some View {
        ScrollView {
            content.background(GeometryReader { geometry in
                Color.clear.onAppear { contentHeight = geometry.size.height }
                    .onChange(of: geometry.size.height) { contentHeight = $0 }
            })
        }.frame(height: min(max(contentHeight, 1), maxHeight))
    }
}
