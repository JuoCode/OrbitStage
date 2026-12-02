import SwiftUI

struct SettingsPopoverView: View {
    @ObservedObject var controller: StageController
    @ObservedObject var permissions: PermissionsManager
    @ObservedObject var launchAtLogin: LaunchAtLoginManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OrbitStage")
                        .font(.system(size: 15, weight: .semibold))
                    Text(statusSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $controller.isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            // Permissions checklist (shown only when missing)
            if !permissions.accessibilityGranted || !permissions.screenRecordingGranted {
                VStack(alignment: .leading, spacing: 8) {
                    Text("需要系统权限")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.orange)

                    if !permissions.accessibilityGranted {
                        permissionRow(
                            title: "辅助功能权限",
                            subtitle: "用于监听窗口缩放、居中与读取 Dock 角标",
                            actionTitle: "去授权"
                        ) {
                            permissions.requestAccessibility()
                            permissions.openAccessibilitySettings()
                        }
                    }

                    if !permissions.screenRecordingGranted {
                        permissionRow(
                            title: "屏幕录制权限",
                            subtitle: "用于实时显示四周其他窗口的缩略图画面",
                            actionTitle: "去授权"
                        ) {
                            permissions.requestScreenRecording()
                            permissions.openScreenRecordingSettings()
                        }
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Quick Actions row
            HStack(spacing: 8) {
                Button {
                    controller.toggleZenMode()
                } label: {
                    Label(controller.zenMode ? "退出专注隐身" : "纯净专注", systemImage: controller.zenMode ? "eye" : "eye.slash")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(controller.zenMode ? .accentColor : nil)
                .disabled(!controller.isEnabled)

                Button {
                    controller.centerCurrentWindowNow()
                } label: {
                    Label("居中当前", systemImage: "viewfinder")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!permissions.accessibilityGranted)
            }

            Divider()

            // Behavior & Visual Toggles
            VStack(alignment: .leading, spacing: 8) {
                Toggle("自动隐藏其他窗口（只留当前）", isOn: $controller.hideOtherApps)
                Toggle("点击缩略图后自动居中", isOn: $controller.centerOnClick)
                Toggle("记住每个 App 的居中尺寸", isOn: $controller.rememberAppSizes)
                Toggle("微弧幕 3D 透视效果", isOn: $controller.enable3DPerspective)
                Toggle("登录时自动启动", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
            }
            .font(.system(size: 12.5))

            Divider()

            // Layout tuning
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("缩略图大小")
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $controller.sizePreset) {
                        ForEach(ThumbnailSizePreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 126)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("环绕间距")
                            .font(.system(size: 12.5))
                        Spacer()
                        Text("\(Int(controller.activeClearance)) px")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $controller.activeClearance, in: 4...48, step: 2)
                }
            }

            // Pinned-visible whitelist
            if controller.hideOtherApps {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("常驻白名单（不自动隐藏）")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let bid = controller.activeBundleID, !controller.activeAppName.isEmpty {
                            let isPinned = controller.pinnedVisibleBundleIDs.contains(bid)
                            Button(isPinned ? "取消固定当前" : "固定 \(controller.activeAppName)") {
                                controller.togglePinVisible(bundleID: bid, appName: controller.activeAppName)
                            }
                            .font(.system(size: 11))
                            .controlSize(.mini)
                        }
                    }

                    if !controller.pinnedAppEntries.isEmpty {
                        VStack(spacing: 4) {
                            ForEach(controller.pinnedAppEntries) { entry in
                                HStack {
                                    Text(entry.name)
                                        .font(.system(size: 11.5))
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        controller.removePinnedVisible(bundleID: entry.bundleID)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }
                }
            }

            if !controller.ignoredAppEntries.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("已忽略的浮窗/工具（不参与 Stage）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 4) {
                        ForEach(controller.ignoredAppEntries) { entry in
                            HStack {
                                Text(entry.name)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    controller.removeIgnoredApp(bundleID: entry.bundleID)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
            }

            Divider()

            // Shortcut cheat-sheet & Footer
            VStack(alignment: .leading, spacing: 6) {
                Text("⇧+点击 同台双开 · ⌃⌥+方向键 切换 · ⌥⌘Z 专注隐身")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)

                if let err = controller.captureService.lastError {
                    Text("截屏提示：\(err)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Text("当前漂浮窗口：\(controller.trackedWindowCount) 个")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("退出") {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 312)
        .onAppear {
            permissions.refresh()
            launchAtLogin.refresh()
        }
    }

    private var statusSubtitle: String {
        if !controller.isEnabled {
            return "已暂停 · 快捷键 ⌥⌘O"
        }
        if controller.zenMode {
            return "纯净专注模式中 · 快捷键 ⌥⌘Z"
        }
        return "运行中 · 开关 ⌥⌘O"
    }

    private func permissionRow(title: String, subtitle: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(actionTitle, action: action)
                .controlSize(.small)
        }
    }
}
