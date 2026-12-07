import SwiftUI

@MainActor final class JoinRequest: ObservableObject {
    static let shared = JoinRequest()
    @Published var presented = false
    var suggestion = ""
    func show(_ link: String = "") { suggestion = link; presented = true }
    func join(_ invite: RoomInvitation) throws {
        if let existing = DocumentTabs.shared.items.first(where: {
            $0.document.room.joinedInvitation?.endpointID == invite.endpointID && $0.document.room.running
        }) { DocumentTabs.shared.select(existing.id); return }
        let doc = try RoomDocument(type:"studio.creativeroom.document")
        NSDocumentController.shared.addDocument(doc)
        doc.displayName = "Shared design"
        DocumentTabs.shared.present(doc)
        doc.room.start(invitation:invite)
    }
}

struct JoinRoomSheet: View {
    @State private var link: String
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    init(_ suggestion: String) { _link = State(initialValue:suggestion) }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Join a live document").font(.title2.bold())
            Text("Paste the invite from the person hosting the design.").foregroundStyle(.secondary)
            TextField("CreativeRoom invite link",text:$link).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Invite link")
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join") {
                    guard let invite = RoomInvitation(link) else { return }
                    do { try JoinRequest.shared.join(invite); dismiss() } catch { failure = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(RoomInvitation(link) == nil)
            }
        }.frame(width:360).padding(20)
    }
}

struct LiveControls: View {
    @ObservedObject var room: LiveRoom
    @State private var opened = false
    @State private var copied = false
    @State private var access = RoomAccess.edit
    var body: some View {
        HStack(spacing:4) {
            if room.connected {
                HStack(spacing:-5) {
                    ForEach(room.members.prefix(5)) { member in
                        Button {
                            if member.id == room.myID { opened = true }
                            else { room.follow(room.following == member.id ? nil : member.id) }
                        } label: {
                            StudioAvatar(profile:member.profile, size:23)
                                .overlay(Circle().stroke(Color(nsColor:member.color),lineWidth:2))
                        }.buttonStyle(.plain)
                        .help(member.id == room.myID ? "Session details" : "Follow " + member.profile.name)
                    }
                    if room.members.count > 5 {
                        Button("+\(room.members.count - 5)") { opened = true }.buttonStyle(.plain).padding(.leading,8)
                    }
                }
                if let member = room.members.first(where: { $0.id == room.following }) {
                    Button { room.follow(nil) } label: {
                        Label("Following " + member.profile.name, systemImage:"xmark.circle.fill").lineLimit(1)
                    }.buttonStyle(.plain).font(.caption).help("Stop following")
                }
            }
            Button { opened.toggle() } label: {
                Image(systemName: room.running ? "person.2.fill" : "person.2.badge.plus")
                    .frame(width:27,height:26).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Live collaboration").accessibilityLabel("Live collaboration")
                .popover(isPresented:$opened,arrowEdge:.bottom) { panel }
        }.onChange(of:room.invite) { copied = false }
        .onChange(of:access) { copied = false }
        .onChange(of:room.notice) { if room.notice != nil { opened = true } }
    }
    private var panel: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Live collaboration").font(.headline)
            if let notice = room.notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            if room.phase == .offline {
                Text("Invite people to edit this document while it’s open on your Mac.").font(.callout).foregroundStyle(.secondary)
                Button("Start session") { room.start() }.buttonStyle(.borderedProminent)
                Button("Join with invite…") { opened = false; JoinRequest.shared.show() }
            } else {
                if !room.connected { HStack { ProgressView().controlSize(.small); Text(room.phase == .joining ? "Joining document…" : "Preparing invite…") } }
                if let link = access == .edit ? room.invite : room.commentInvite {
                    Text("Invite access").font(.caption.weight(.semibold))
                    Picker("Invite access",selection:$access) {
                        Text("Can edit").tag(RoomAccess.edit)
                        Text("Can comment").tag(RoomAccess.comment)
                    }.pickerStyle(.segmented).labelsHidden()
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link,forType:.string); copied = true }
                    label: { Label(copied ? "Invite copied" : "Copy invite link", systemImage: copied ? "checkmark" : "link") }
                    Text(access == .edit ? "This link is reusable. Guests can edit whenever you start this document’s session." : "This link is reusable. Guests can view and comment whenever you start this document’s session.").font(.caption).foregroundStyle(.secondary)
                }
                if !room.members.isEmpty {
                    Divider()
                    Text("People · \(room.members.count)").font(.caption.bold())
                    ScrollView {
                        VStack(alignment:.leading,spacing:8) {
                            ForEach(room.members) { m in
                                HStack {
                                    StudioAvatar(profile:m.profile,size:26).overlay(Circle().stroke(Color(nsColor:m.color),lineWidth:1.5))
                                    VStack(alignment:.leading) { Text(m.profile.name); Text(verbatim:"@"+m.profile.username).font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                    if m.id == room.myID { Text("You").font(.caption) }
                                    if m.access == .comment { Image(systemName:"bubble.left").help("Can comment") }
                                    if m.id != room.myID {
                                        Button(room.following == m.id ? "Unfollow" : "Follow") {
                                            room.follow(room.following == m.id ? nil : m.id); opened = false
                                        }.controlSize(.small)
                                    }
                                    if m.id == "host" { Text("Host").font(.caption) }
                                }
                            }
                        }.padding(2)
                    }.frame(height:min(200, CGFloat(room.members.count)*39))
                }
                Button(room.phase == .hosting || room.phase == .starting ? "End session" : "Leave session") { room.leaveSession() }
            }
        }.padding(15).frame(width:265)
    }
}
