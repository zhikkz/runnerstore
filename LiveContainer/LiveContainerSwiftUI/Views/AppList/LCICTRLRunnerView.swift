//
//  LCICTRLRunnerView.swift
//  LiveContainer
//
//  Sheet behind the iCTRL button in My Apps: what the built-in iCTRL runner
//  is, whether it can start right now, and the button that starts it.
//

import SwiftUI

struct LCICTRLRunnerView: View {
    @Binding var isPresent: Bool
    let onStart: () -> Void

    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @State private var ddiMounted = LCUtils.isDeveloperDiskImageMounted()
    @State private var hasDeveloperDirectory = LCUtils.hasDeveloperDirectory()

    private var runnerInfo: BuiltInICTRLRunnerAppInfo { BuiltInICTRLRunnerAppInfo.shared }

    init(isPresent: Binding<Bool>, onStart: @escaping () -> Void) {
        self._isPresent = isPresent
        self.onStart = onStart
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack(spacing: 14) {
                        if let icon = runnerInfo.iconIsDarkIcon(darkModeIcon) {
                            IconImageView(icon: icon)
                                .frame(width: 56, height: 56)
                        } else {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 32))
                                .foregroundColor(.green)
                                .frame(width: 56, height: 56)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("iCTRL Runner")
                                .font(.headline)
                            Text("lc.ictrl.version".loc + " " + runnerInfo.serverVersion)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if let commit = runnerInfo.sourceCommit {
                                Text("iCTRL@" + String(commit.prefix(7)))
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    Text("lc.ictrl.about".loc)
                        .font(.subheadline)
                }

                Section {
                    HStack {
                        Label("lc.ictrl.ddi".loc, systemImage: "externaldrive.badge.checkmark")
                        Spacer()
                        Text(ddiMounted ? "lc.ictrl.ddi.mounted".loc : "lc.ictrl.ddi.notMounted".loc)
                            .foregroundColor(ddiMounted ? .green : .orange)
                    }
                    if !ddiMounted {
                        Text(hasDeveloperDirectory ? "lc.ictrl.ddi.adviceRemount".loc : "lc.ictrl.ddi.adviceDeveloperMode".loc)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    Text("lc.ictrl.firstLaunchTip".loc)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } header: {
                    Text("lc.ictrl.requirements".loc)
                }

                Section {
                    Button {
                        isPresent = false
                        onStart()
                    } label: {
                        HStack {
                            Spacer()
                            Label("lc.ictrl.start".loc, systemImage: "play.fill")
                                .font(.headline)
                            Spacer()
                        }
                    }
                } footer: {
                    Text("lc.ictrl.takeoverTip".loc)
                }
            }
            .navigationTitle("iCTRL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc) {
                        isPresent = false
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        refreshStatus()
                    } label: {
                        Label("lc.ictrl.refresh".loc, systemImage: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                refreshStatus()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                refreshStatus()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func refreshStatus() {
        ddiMounted = LCUtils.isDeveloperDiskImageMounted()
        hasDeveloperDirectory = LCUtils.hasDeveloperDirectory()
    }
}
