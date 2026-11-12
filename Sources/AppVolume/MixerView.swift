import SwiftUI
import AppKit

struct MixerView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if mixer.permissionDenied {
                permissionNotice
            }

            masterSection

            Divider()

            appsSection

            Divider()

            outputSection

            Divider()

            footer
        }
        .padding(16)
        .frame(width: 320)
    }

    private var header: some View {
        HStack {
            Text("الصوت")
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            Button {
                mixer.resetAll()
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.plain)
            .help("إعادة ضبط كل التطبيقات")
        }
    }

    private var permissionNotice: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("يحتاج التطبيق إذن تسجيل صوت النظام")
                    .font(.system(size: 11, weight: .medium))
                Button("فتح إعدادات الخصوصية") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
                .font(.system(size: 11))
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var masterSection: some View {
        HStack(spacing: 10) {
            Button {
                mixer.toggleMasterMute()
            } label: {
                Image(systemName: mixer.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 20)
            }
            .buttonStyle(.plain)

            Slider(value: Binding(
                get: { Double(mixer.masterVolume) },
                set: { mixer.setMasterVolume(Float($0)) }
            ), in: 0...1)
            .controlSize(.small)
        }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("التطبيقات")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            if mixer.apps.isEmpty {
                Text("لا يوجد تطبيق يشغّل صوتًا الآن")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(mixer.apps) { app in
                    AppRow(app: app, mixer: mixer)
                }
            }
        }
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("جهاز الإخراج")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            ForEach(mixer.devices) { device in
                Button {
                    mixer.selectDevice(device)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: device.isHeadphoneLike ? "headphones" : "laptopcomputer")
                            .frame(width: 18)
                            .foregroundStyle(device.id == mixer.defaultDeviceID ? Color.accentColor : .secondary)
                        Text(device.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer()
                        if device.id == mixer.defaultDeviceID {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("إعدادات الصوت…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            Spacer()
            Button("إنهاء") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}

private struct AppRow: View {
    let app: AppAudioItem
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                } else {
                    Image(systemName: "app").frame(width: 16, height: 16)
                }
                Text(app.name).font(.system(size: 12)).lineLimit(1)
                Spacer()
                Text("\(Int((app.isMuted ? 0 : app.volume) * 100))%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button {
                    mixer.toggleMute(app)
                } label: {
                    Image(systemName: app.isMuted ? "speaker.slash.fill" : "speaker.fill")
                        .frame(width: 16)
                        .foregroundStyle(app.isMuted ? Color.red : Color.secondary)
                }
                .buttonStyle(.plain)

                Slider(value: Binding(
                    get: { Double(app.volume) },
                    set: { mixer.setVolume(Float($0), for: app) }
                ), in: 0...1)
                .controlSize(.small)
                .disabled(app.isMuted)
            }
        }
    }
}
