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
                    Text(L10n.t("Permissions Required", "需要系统权限"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.orange)

                    if !permissions.accessibilityGranted {
                        permissionRow(
                            title: L10n.t("Accessibility", "辅助功能权限"),
                            subtitle: L10n.t("Move, resize, or close windows and read Dock badges", "用于移动、调整或关闭窗口，以及读取 Dock 角标"),
                            actionTitle: L10n.t("Grant", "去授权")
                        ) {
                            permissions.requestAccessibility()
                            permissions.openAccessibilitySettings()
                        }
                    }

                    if !permissions.screenRecordingGranted {
                        permissionRow(
                            title: L10n.t("Screen Recording", "屏幕录制权限"),
                            subtitle: L10n.t("Render live thumbnails of your other windows", "用于实时显示四周其他窗口的缩略图画面"),
                            actionTitle: L10n.t("Grant", "去授权")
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
                    Label(
                        controller.zenMode
                            ? L10n.t("Exit Zen Mode", "退出专注隐身")
                            : L10n.t("Zen Mode", "纯净专注"),
                        systemImage: controller.zenMode ? "eye" : "eye.slash"
                    )
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(controller.zenMode ? .accentColor : nil)
                .disabled(!controller.isEnabled)

                Button {
                    controller.centerCurrentWindowNow()
                } label: {
                    Label(L10n.t("Center Active", "居中当前"), systemImage: "viewfinder")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!permissions.accessibilityGranted)
            }

            Divider()

            // Behavior & Visual Toggles
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.t("Auto-hide other windows", "自动隐藏其他窗口（只留当前）"), isOn: $controller.hideOtherApps)
                Toggle(L10n.t("Center window on click", "点击缩略图后自动居中"), isOn: $controller.centerOnClick)
                Toggle(L10n.t("Remember per-app window size", "记住每个 App 的居中尺寸"), isOn: $controller.rememberAppSizes)
                Toggle(L10n.t("Enable top & bottom slots", "开启上下槽位"), isOn: $controller.enableTopBottomSlots)
                Toggle(L10n.t("3D arc perspective", "微弧幕 3D 透视效果"), isOn: $controller.enable3DPerspective)
                Toggle(L10n.t("Launch at login", "登录时自动启动"), isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
            }
            .font(.system(size: 12.5))

            Divider()

            // Layout tuning
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("Thumbnail Size", "缩略图大小"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $controller.sizePreset) {
                        ForEach(ThumbnailSizePreset.allCases) { preset in
                            Text(preset.label).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 146)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(L10n.t("Orbit Gap", "环绕间距"))
                            .font(.system(size: 12.5))
                        Spacer()
                        Text("\(Int(controller.activeClearance)) px")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $controller.activeClearance, in: 4...48, step: 2)
                }

                HStack {
                    Text(L10n.t("Language", "界面语言"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $controller.appLanguage) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 118)
                }
            }

            // Pinned-visible whitelist
            if controller.hideOtherApps {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.t("Always Visible Apps", "常驻白名单（不自动隐藏）"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let bid = controller.activeBundleID, !controller.activeAppName.isEmpty {
                            let isPinned = controller.pinnedVisibleBundleIDs.contains(bid)
                            Button(
                                isPinned
                                    ? L10n.t("Unpin Current", "取消固定当前")
                                    : L10n.t("Pin \(controller.activeAppName)", "固定 \(controller.activeAppName)")
                            ) {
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
                    Text(L10n.t("Ignored Floating Utilities", "已忽略的浮窗/工具（不参与 Stage）"))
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
                Text(L10n.t(
                    "⇧+Click Co-Stage · ⌃⌥+Arrows Switch · ⌥⌘Z Zen",
                    "⇧+点击 同台双开 · ⌃⌥+方向键 切换 · ⌥⌘Z 专注隐身"
                ))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

                if let message = controller.windowCloseMessage {
                    Text(message)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let err = controller.captureService.lastError {
                    Text(L10n.t("Capture note: \(err)", "截屏提示：\(err)"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Text(L10n.t(
                        "Orbiting windows: \(controller.trackedWindowCount)",
                        "当前漂浮窗口：\(controller.trackedWindowCount) 个"
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.t("Quit", "退出")) {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 318)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            permissions.refresh()
            launchAtLogin.refresh()
        }
    }

    private var statusSubtitle: String {
        if !controller.isEnabled {
            return L10n.t("Paused · Toggle ⌥⌘O", "已暂停 · 快捷键 ⌥⌘O")
        }
        if controller.zenMode {
            return L10n.t("Zen Mode · Toggle ⌥⌘Z", "纯净专注模式中 · 快捷键 ⌥⌘Z")
        }
        return L10n.t("Active · Toggle ⌥⌘O", "运行中 · 开关 ⌥⌘O")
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
