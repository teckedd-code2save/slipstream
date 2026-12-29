import SwiftUI
import AppKit

let lavender = Color(red: 0.62, green: 0.61, blue: 0.98)

struct SlipstreamMark: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height), x = rect.midX - s/2, y = rect.midY - s/2
        func p(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: x + a*s, y: y + b*s) }
        var path = Path()
        path.move(to:p(0.13,0.60)); path.addCurve(to:p(0.92,0.12),control1:p(0.32,0.12),control2:p(0.61,0.03))
        path.addCurve(to:p(0.56,0.35),control1:p(0.76,0.13),control2:p(0.67,0.20))
        path.addCurve(to:p(0.13,0.60),control1:p(0.38,0.63),control2:p(0.29,0.66)); path.closeSubpath()
        path.move(to:p(0.08,0.87)); path.addCurve(to:p(0.81,0.39),control1:p(0.38,0.87),control2:p(0.46,0.35))
        path.addCurve(to:p(0.49,0.86),control1:p(0.72,0.58),control2:p(0.66,0.76))
        path.addCurve(to:p(0.08,0.87),control1:p(0.33,0.96),control2:p(0.18,0.93)); path.closeSubpath()
        return path
    }
}
struct BrandLogo: View {
    var size: CGFloat = 42
    var glow = false
    var body: some View {
        SlipstreamMark().fill(LinearGradient(colors:[.white, Color(red:0.78,green:0.72,blue:1)], startPoint:.topLeading,endPoint:.bottomTrailing))
            .frame(width:size,height:size)
            .shadow(color: lavender.opacity(glow ? 0.95 : 0.15), radius: glow ? 13 : 3, x:0,y:2)
            .accessibilityLabel("Slipstream")
    }
}
struct NativeBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material; view.blendingMode = .behindWindow; view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}
struct GlassSurface: ViewModifier {
    var corner: CGFloat
    var emphasis: Bool = false
    func body(content: Content) -> some View {
        content.background {
            ZStack {
                NativeBlur(material: emphasis ? .hudWindow : .underWindowBackground)
                Color.primary.opacity(0.045)
                LinearGradient(colors:[lavender.opacity(emphasis ? 0.20 : 0.09), .clear],startPoint:.topLeading,endPoint:.bottomTrailing)
            }.clipShape(RoundedRectangle(cornerRadius:corner,style:.continuous)).allowsHitTesting(false)
        }.overlay(RoundedRectangle(cornerRadius:corner,style:.continuous).strokeBorder(.white.opacity(0.25),lineWidth:1).allowsHitTesting(false))
    }
}
extension View {
    func glass(_ corner: CGFloat = 22, emphasis: Bool = false) -> some View { modifier(GlassSurface(corner:corner,emphasis:emphasis)) }
}
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment:.leading,spacing:0) { content }.padding(16)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(.primary.opacity(0.14)))
    }
}
struct SectionTitle: View {
    var title: String; var subtitle: String
    var body: some View { VStack(alignment:.leading,spacing:4) { Text(title).font(.system(size:26,weight:.semibold)); Text(subtitle).foregroundStyle(.secondary).font(.system(size:13)) } }
}
struct LineRow<Content: View>: View {
    var title: String
    @ViewBuilder var control: Content
    var body: some View { HStack(spacing:12) { Text(title).font(.system(size:13)).fixedSize(horizontal:true,vertical:false); Spacer(); control }.padding(.vertical,8) }
}
@MainActor struct PermissionRows: View {
    @ObservedObject var state: AssistantState
    private func status(_ access: Access) -> String {
        if !state.permissionEnabled(access) { return "Disabled" }
        if access == .accessibility && Access.scoped {
            if Access.systemControl { return "All apps" }
            return state.grantedAccess.contains(access) ? "Per app" : "Access needed"
        }
        if state.grantedAccess.contains(access) { return "Allowed" }
        return "Access needed"
    }
    private func detail(_ access: Access) -> String {
        if access == .accessibility && Access.scoped && Access.systemControl { return "System & App Protection Override" }
        if access == .accessibility && Access.scoped, let pid = state.permissionTarget,
           let name = NSRunningApplication(processIdentifier: pid)?.localizedName {
            return "System & App Protection Override · " + name
        }
        return access.detail
    }
    var body: some View {
        ForEach(Access.allCases) { access in
            HStack(spacing: 10) {
                Image(systemName: access.icon).font(.system(size: 17)).frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(access.title).font(.system(size: 13, weight: .medium))
                    Text(detail(access)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(status(access)).font(.caption).foregroundStyle(.secondary)
                if state.grantedAccess.contains(access) {
                    Toggle(access.title, isOn: Binding(get: { state.permissionEnabled(access) },
                        set: { state.setPermission(access, enabled: $0) }))
                        .labelsHidden().toggleStyle(.switch).tint(lavender)
                } else {
                    Button("Grant") { state.setPermission(access, enabled: true) }.controlSize(.small)
                        .disabled(state.requestingAccess != nil)
                    Button("Settings") { state.openPrivacy(access) }.controlSize(.small)
                }
                Button("Recheck") { state.recheckPermission(access) }.controlSize(.small)
                    .disabled(state.requestingAccess != nil)
            }.padding(.vertical, 6)
            if access != .accessibility { Divider() }
        }
        .onAppear { state.settingsOpened() }
    }
}
