import SwiftUI
import UIKit

extension Color {
    static let ink = Color(red: 0.043, green: 0.059, blue: 0.094)
    static let pad = Color(red: 0.086, green: 0.110, blue: 0.157)
    static let key = Color(red: 0.122, green: 0.153, blue: 0.212)
    static let pressed = Color(red: 0.227, green: 0.275, blue: 0.361)
    static let amber = Color(red: 1, green: 0.706, blue: 0.329)
}

private struct KeyStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundColor(.white)
            .background(RoundedRectangle(cornerRadius: 18).fill(c.isPressed ? Color.pressed : Color.key))
            .contentShape(Rectangle())
    }
}

struct RemoteView: View {
    @EnvironmentObject private var model: RemoteModel
    @FocusState private var lineFocused: Bool
    @State private var options = false
    @State private var askAddress = false
    @State private var address = ""
    @State private var allApps = false

    private let quick = [("YouTube", "com.google.android.youtube"), ("Peacock", "com.peacocktv.peacockandroid"), ("Moonlight", "com.limelight")]

    var body: some View {
        VStack(spacing: 10) {
            top
            if !model.typing {
                HStack(spacing: 8) {
                    ForEach(quick, id: \.1) { q in key { model.send("O" + q.1) } label: { Text(q.0).font(.system(size: 15, weight: .medium)) } }
                }.frame(height: 46)
            }
            tabs
            ZStack {
                if model.arrows { DpadView() } else {
                    PadView(model: model)
                    if model.connected {
                        VStack(spacing: 8) {
                            Text("Slide to move, tap to click")
                            Text("Two fingers to scroll")
                            Text("Hold, then slide to drag")
                        }
                        .font(.system(size: 14)).foregroundColor(.white.opacity(0.35)).allowsHitTesting(false)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(model.connected ? 1 : 0.5)
            if model.typing { typingRow } else { buttons }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(Color.ink.ignoresSafeArea())
        .overlay(alignment: .top) { toast }
        .sheet(isPresented: $model.askingCode) { CodeSheet().environmentObject(model) }
        .sheet(isPresented: $allApps) { appList }
        .sheet(isPresented: $askAddress) { addressSheet }
        .confirmationDialog("Connection", isPresented: $options, titleVisibility: .visible) {
            Button("Type the TV's address") { askAddress = true }
            Button("Pair with a different TV", role: .destructive) { model.forget() }
        }
        .onChange(of: model.typing) { on in
            if on { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { lineFocused = true } } else { lineFocused = false }
        }
    }

    private var top: some View {
        Button { options = true } label: {
            HStack(spacing: 10) {
                Circle().fill(model.connected ? Color(red: 0.357, green: 0.820, blue: 0.545) : .amber).frame(width: 10, height: 10)
                Text(model.statusText).font(.system(size: 16, weight: .medium)).foregroundColor(.white)
                Spacer()
                Image(systemName: "ellipsis").foregroundColor(.white.opacity(0.6))
            }.padding(.horizontal, 6).frame(height: 44).contentShape(Rectangle())
        }
    }

    private var tabs: some View {
        HStack(spacing: 0) { tab("Touchpad", false); tab("D-pad", true) }
            .padding(4).frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.pad))
    }

    private func tab(_ name: String, _ arrows: Bool) -> some View {
        Button { model.arrows = arrows } label: {
            Text(name).font(.system(size: 15, weight: .medium))
                .foregroundColor(.white.opacity(model.arrows == arrows ? 1 : 0.7))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 16).fill(model.arrows == arrows ? Color.pressed : .clear))
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(model.arrows == arrows ? .isSelected : [])
    }

    private func key<L: View>(_ act: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            act()
        } label: { label() }
        .buttonStyle(KeyStyle())
    }

    private func icon(_ symbol: String, _ name: String, _ act: @escaping () -> Void) -> some View {
        key(act) { Image(systemName: symbol).font(.system(size: 21, weight: .medium)) }.accessibilityLabel(name)
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                icon("arrow.left", "Back") { model.send("Kback") }
                icon("house", "Home") { model.send("Khome") }
                icon("square.on.square", "Recent apps") { model.send("Krecent") }
            }.frame(height: 56)
            HStack(spacing: 8) {
                icon("backward.end.fill", "Previous") { model.send("Kprev") }
                icon("playpause.fill", "Play or pause") { model.send("Kplay") }
                icon("forward.end.fill", "Next") { model.send("Knext") }
            }.frame(height: 56)
            HStack(spacing: 8) {
                icon("speaker.minus", "Volume down") { model.send("Kdown") }
                icon("speaker.plus", "Volume up") { model.send("Kup") }
                icon("keyboard", "Type") { model.openKeyboard() }
                icon("square.grid.2x2", "All apps") {
                    if model.connected && !model.tvApps.isEmpty { allApps = true } else { model.say("Not connected to your TV yet") }
                }
            }.frame(height: 56)
        }
    }

    private var typingRow: some View {
        HStack(spacing: 8) {
            TextField("Type on the TV", text: $model.line)
                .focused($lineFocused)
                .submitLabel(.go)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 14).frame(height: 50)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.key))
                .onChange(of: model.line) { s in model.typed(s) }
                .onSubmit { model.enter() }
            Button("Done") { model.closeKeyboard() }
                .font(.system(size: 15, weight: .medium)).foregroundColor(.white)
                .padding(.horizontal, 16).frame(height: 50)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.key))
        }
    }

    @ViewBuilder private var toast: some View {
        if let t = model.toast {
            Text(t).font(.system(size: 14)).multilineTextAlignment(.center).foregroundColor(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.pressed))
                .padding(.top, 50).padding(.horizontal, 24)
                .allowsHitTesting(false)
        }
    }

    private var appList: some View {
        NavigationView {
            List(model.tvApps) { a in
                Button(a.name) { model.send("O" + a.id); allApps = false }.foregroundColor(.white)
            }
            .navigationTitle("Open on the TV").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { allApps = false } } }
        }.navigationViewStyle(.stack).preferredColorScheme(.dark)
    }

    private var addressSheet: some View {
        NavigationView {
            Form {
                Section(footer: Text("Perch Receiver shows it under the code. Leave this empty to search automatically.")) {
                    TextField("Like 192.168.1.50", text: $address).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
            }
            .navigationTitle("The TV's address").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { askAddress = false } }
                ToolbarItem(placement: .confirmationAction) { Button("Connect") { askAddress = false; model.useAddress(address) } }
            }
        }.navigationViewStyle(.stack).preferredColorScheme(.dark)
    }
}

private struct CodeSheet: View {
    @EnvironmentObject private var model: RemoteModel
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Text(model.codeMessage).multilineTextAlignment(.center).foregroundColor(.white.opacity(0.8))
                TextField("000000", text: $code)
                    .keyboardType(.numberPad).focused($focused)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 44, weight: .light, design: .rounded)).foregroundColor(.amber)
                Button("Pair") { model.answer(code) }
                    .font(.system(size: 17, weight: .semibold)).foregroundColor(.ink)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.amber.opacity(code.count == 6 ? 1 : 0.5)))
                    .disabled(code.count != 6)
                Spacer()
            }
            .padding(24)
            .navigationTitle(model.codeTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Search again") { model.answer("") } } }
        }
        .navigationViewStyle(.stack).preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { focused = true } }
        .onChange(of: model.codeMessage) { _ in code = "" }
    }
}
