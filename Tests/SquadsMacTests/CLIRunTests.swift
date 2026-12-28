import Foundation
import Testing

@testable import SquadsMac

/// `CLI.run` against stand-ins for the CLI, so the drain is exercised rather
/// than described. Serialised: `SQUADS_CLI_BIN` is one setting for the process.
@Suite("Running the CLI", .serialized)
struct CLIRunTests {
    private func pointAt(_ binary: String) {
        setenv("SQUADS_CLI_BIN", binary, 1)
    }

    @Test("stdout comes back whole, and stdin is what carries the body")
    func roundTrip() async throws {
        pointAt("/bin/cat")
        let said = try await CLI.run([], input: "one\ntwo\n")
        #expect(said == "one\ntwo\n")
    }

    @Test("a body bigger than the pipe buffer does not stall")
    func bigBody() async throws {
        pointAt("/bin/cat")
        // Well past the 64 KB a pipe holds, so the child has to be read from
        // while it is still being written to.
        let body = String(repeating: "the quick brown fox\n", count: 60_000)
        let said = try await CLI.run([], input: body)
        #expect(said.count == body.count)
    }

    @Test("a failing command reports what it complained about")
    func failure() async throws {
        pointAt("/bin/sh")
        await #expect(throws: CLI.Failure.self) {
            _ = try await CLI.run(["-c", "echo 'that chat is gone' 1>&2; exit 3"])
        }
        do {
            _ = try await CLI.run(["-c", "echo 'that chat is gone' 1>&2; exit 3"])
        } catch let failure as CLI.Failure {
            #expect(failure.errorDescription == "that chat is gone")
        }
    }

    /// The wedge this suite exists for: a chat full of images ran a process each
    /// and every one of them waited on a thread, until there were none left.
    @Test("more runs at once than the machine has threads all finish")
    func manyAtOnce() async throws {
        pointAt("/bin/echo")
        let wanted = 64
        let said = await withTaskGroup(of: String?.self) { group in
            for n in 0..<wanted {
                group.addTask { try? await CLI.run(["line \(n)"]) }
            }
            var all: [String] = []
            for await one in group {
                if let one { all.append(one) }
            }
            return all
        }
        #expect(said.count == wanted)
        #expect(Set(said) == Set((0..<wanted).map { "line \($0)\n" }))
    }

    /// `MyPresence.release()` lives here rather than in a suite of its own: it
    /// runs a CLI of its own, and `SQUADS_CLI_BIN` is one setting for the
    /// process, so the two cannot be pointed at stand-ins side by side.
    @Test("the quit asks the CLI to hand your availability back, and waits")
    func releaseWaitsForTheReset() throws {
        let said = URL.temporaryDirectory.appending(path: "presence-\(UUID().uuidString)")
        pointAt(try standIn("#!/bin/sh\necho \"$@\" > \"\(said.path)\"\n"))
        MyPresence.release()
        // It waited, so the file is written by the time it comes back.
        let arguments = try String(contentsOf: said, encoding: .utf8)
        #expect(arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            == "users presence --set reset")
    }

    /// Off the main actor and with a cap of its own: the wait holds the thread
    /// it runs on, and the real one is two seconds — long enough to starve the
    /// timing tests that need the main thread while it does.
    @Test("a CLI that hangs on the way out does not hold the quit")
    func releaseGivesUp() throws {
        pointAt(try standIn("#!/bin/sh\nsleep 30\n"))
        let started = ContinuousClock.now
        MyPresence.release(waitingUpTo: .milliseconds(200))
        #expect(started.duration(to: .now) < .seconds(2))
    }

    /// A chat holding one message of yours. The stand-in CLI answers every fetch
    /// with nothing, so what is on screen is what the window put there.
    @MainActor
    private func conversation(_ id: Message.ID) async -> Conversation {
        let model = Conversation()
        model.me = "me"
        model.cache["19:kettle@thread.v2"] = [Message(
            id: id, author: "Ada", authorMRI: "me", at: Date(),
            blocks: HTMLText.plain("old words"), mine: true, editable: "<p>old words</p>"
        )]
        await model.open("19:kettle@thread.v2")
        return model
    }

    @Test("an edit is handed to the CLI on stdin")
    @MainActor
    func savesAnEdit() async throws {
        let said = URL.temporaryDirectory.appending(path: "edit-\(UUID().uuidString)")
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = edit ] || { echo '[]'; exit 0; }
        { echo "$@"; cat; } > "\(said.path)"
        """))
        let model = await conversation("1893537901424")
        #expect(model.editLast())
        #expect(model.editing?.text.plain == "old words")
        await model.saveEdit(RichText(plain: "new\nwords"))
        #expect(model.editing == nil)
        #expect(model.failedEdit == nil)
        #expect(model.messages.map(\.editable) == ["<p>new<br />words</p>"])
        #expect(try String(contentsOf: said, encoding: .utf8)
            == "chats edit 19:kettle@thread.v2 1893537901424 --stdin --html\n<p>new<br />words</p>")
    }

    @Test("a refused edit puts the old words back and keeps the new ones")
    @MainActor
    func refusedEdit() async throws {
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = edit ] || { echo '[]'; exit 0; }
        cat > /dev/null; echo 'Cannot edit a deleted message' 1>&2; exit 1
        """))
        let model = await conversation("1893537901424")
        #expect(model.editLast())
        await model.saveEdit(RichText(plain: "new words"))
        #expect(model.messages.map(\.editable) == ["<p>old words</p>"])
        #expect(model.messages.map(\.edited) == [false])
        #expect(model.failedEdit?.reason == "Cannot edit a deleted message")
        model.retryEdit()
        #expect(model.editing?.text.plain == "new words")
        #expect(model.failedEdit == nil)
    }

    @Test("a later edit that is saved takes the failure away")
    @MainActor
    func savedAfterRefusal() async throws {
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = edit ] || { echo '[]'; exit 0; }
        grep -q bad && { echo 'No' 1>&2; exit 1; }
        exit 0
        """))
        let model = await conversation("1893537901424")
        #expect(model.editLast())
        await model.saveEdit(RichText(plain: "bad words"))
        #expect(model.failedEdit != nil)
        #expect(model.editLast())
        await model.saveEdit(RichText(plain: "good words"))
        #expect(model.failedEdit == nil)
    }

    @Test("an edit is sent even when its message has left the screen")
    @MainActor
    func savesAnEditOffScreen() async throws {
        let said = URL.temporaryDirectory.appending(path: "edit-\(UUID().uuidString)")
        // The fetch behind the cached page no longer reaches back to the message.
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = edit ] && { cat > "\(said.path)"; exit 0; }
        case "$*" in *messages*) ;; *) echo '[]'; exit 0 ;; esac
        echo '[{"id":"1893537999999","from":"8:other","content":"<p>later</p>","composeTime":"2030-01-02T00:00:00.000Z"}]'
        """))
        let model = Conversation()
        model.me = "me"
        model.cache["19:kettle@thread.v2"] = [Message(
            id: "1893537901424", author: "Ada", authorMRI: "me", at: Date(timeIntervalSince1970: 1),
            blocks: HTMLText.plain("old words"), mine: true, editable: "<p>old words</p>"
        )]
        async let opened: Void = model.open("19:kettle@thread.v2")
        while model.chat == nil { await Task.yield() }
        #expect(model.editLast())
        await opened
        #expect(model.messages.map(\.id) == ["1893537999999"])
        await model.saveEdit(RichText(plain: "new words"))
        #expect((try? String(contentsOf: said, encoding: .utf8)) == "<p>new words</p>")
    }

    /// The files are gone once the CLI has read them, so the stand-in looks.
    private func sendRecorder(_ said: URL) throws -> String {
        try standIn("""
        #!/bin/sh
        case "$2" in send|reply) ;; *) echo '[]'; exit 0 ;; esac
        { for a in "$@"; do [ -f "$a" ] && echo "file $(basename "$a")" || echo "$a"; done
          if [ "$2" = send ]; then cat; fi; } > "\(said.path)"
        """)
    }

    /// What the box holds after these words and an image under them.
    @MainActor
    private func words(_ plain: String, images: Int = 1) async -> RichText {
        let view = RichTextView(state: RichState())
        view.takesFiles = true
        view.load(RichText(plain: plain))
        await view.add(Array(repeating: .bytes(Drawing.png(20, 10)), count: images))
        return view.content
    }

    @Test("images are numbered where they stand, and files go along")
    @MainActor
    func sendsPicturesAndFiles() async throws {
        let said = URL.temporaryDirectory.appending(path: "send-\(UUID().uuidString)")
        pointAt(try sendRecorder(said))
        let model = await conversation("1893537901424")
        model.attach([URL(filePath: "/nowhere/plan.pdf")])
        #expect(model.files.map(\.name) == ["plan.pdf"])
        await model.send(words("look", images: 2))
        #expect(model.files.isEmpty)
        #expect(model.pending.map(\.failure) == [nil])
        #expect(HTMLBlock.pictures(in: model.pending[0].blocks).count == 2)
        #expect(try String(contentsOf: said, encoding: .utf8) == """
        chats\nsend\n19:kettle@thread.v2\n--stdin\n--html\n--image\nfile 1.png\n--image\nfile 2.png
        --attachment\n/nowhere/plan.pdf
        <p>look</p><p><img src="cid:1" width="20" height="10"></p><p><img src="cid:2" width="20" height="10"></p>
        """)
    }

    @Test("a reply can be an image and nothing else")
    @MainActor
    func repliesWithAPicture() async throws {
        let said = URL.temporaryDirectory.appending(path: "reply-\(UUID().uuidString)")
        pointAt(try sendRecorder(said))
        let model = await conversation("1893537901424")
        model.reply(to: "1893537901424")
        await model.send(words(""))
        #expect(model.pending.map(\.failure) == [nil])
        #expect(try String(contentsOf: said, encoding: .utf8) == """
        chats\nreply\n19:kettle@thread.v2\n--message-id\n1893537901424\n--html
        <p><img src="cid:1" width="20" height="10"></p>\n--image\nfile 1.png\n
        """)
    }

    @Test("the files of a reply follow it in a message of their own")
    @MainActor
    func repliesWithAFile() async throws {
        let said = URL.temporaryDirectory.appending(path: "reply-\(UUID().uuidString)")
        pointAt(try standIn("""
        #!/bin/sh
        case "$2" in send|reply) echo "$2 $*" >> "\(said.path)" ;; *) echo '[]' ;; esac
        """))
        let model = await conversation("1893537901424")
        model.reply(to: "1893537901424")
        model.attach([URL(filePath: "/nowhere/plan.pdf")])
        await model.send(RichText(plain: "here"))
        #expect(try String(contentsOf: said, encoding: .utf8) == """
        reply chats reply 19:kettle@thread.v2 --message-id 1893537901424 --html <p>here</p>
        send chats send 19:kettle@thread.v2 --stdin --html --attachment /nowhere/plan.pdf\n
        """)
    }

    @Test("the files of a refused reply wait with it")
    @MainActor
    func holdsFilesOfARefusedReply() async throws {
        let said = URL.temporaryDirectory.appending(path: "send-\(UUID().uuidString)")
        pointAt(try standIn("""
        #!/bin/sh
        case "$2" in
          reply) echo 'No network' 1>&2; exit 1 ;;
          send) echo sent > "\(said.path)" ;;
          *) echo '[]' ;;
        esac
        """))
        let model = await conversation("1893537901424")
        model.reply(to: "1893537901424")
        model.attach([URL(filePath: "/nowhere/plan.pdf")])
        await model.send(RichText(plain: "here"))
        #expect(model.pending.map(\.failure) == ["No network", "No network"])
        #expect(!FileManager.default.fileExists(atPath: said.path))
    }

    @Test("a refused message keeps its images and files for another try")
    @MainActor
    func keepsPicturesAfterRefusal() async throws {
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = send ] || { echo '[]'; exit 0; }
        cat > /dev/null; echo 'No network' 1>&2; exit 1
        """))
        let model = await conversation("1893537901424")
        model.attach([URL(filePath: "/nowhere/plan.pdf")])
        await model.send(words(""))
        #expect(model.pending.map(\.failure) == ["No network"])
        #expect(model.pending.first?.pictures.count == 1)
        #expect(model.pending.first?.files.count == 1)
    }

    @Test("an edit takes no files, and gives back the ones that were waiting")
    @MainActor
    func editTakesNoFiles() async throws {
        pointAt(try standIn("#!/bin/sh\necho '[]'\n"))
        let model = await conversation("1893537901424")
        model.attach([URL(filePath: "/nowhere/plan.pdf")])
        #expect(model.editLast())
        #expect(!model.takesFiles)
        #expect(model.files.isEmpty)
        model.cancel()
        #expect(model.files.count == 1)
    }

    @Test("an edit says when an image was taken out, and only then")
    @MainActor
    func editRemovesAPicture() async throws {
        let said = URL.temporaryDirectory.appending(path: "edit-\(UUID().uuidString)")
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = edit ] || { echo '[]'; exit 0; }
        { echo "$@"; cat; } > "\(said.path)"
        """))
        let picture = #"<img src="https://eu-api.asm.skype.com/v1/objects/0-a/views/imgo">"#
        for (html, flags) in [
            ("<p>a</p><p>\(picture)</p><p>c</p>", ""), ("<p>c</p>", " --remove-images"),
        ] {
            let model = Conversation()
            model.me = "me"
            let old = "<p>a</p><p>\(picture)</p><p>b</p>"
            model.cache["19:kettle@thread.v2"] = [Message(
                id: "1893537901424", author: "Ada", authorMRI: "me", at: Date(),
                blocks: HTMLText.render(old), mine: true, editable: old
            )]
            await model.open("19:kettle@thread.v2")
            #expect(model.editLast())
            await model.saveEdit(RichText(html: html))
            #expect(try String(contentsOf: said, encoding: .utf8)
                == "chats edit 19:kettle@thread.v2 1893537901424 --stdin --html\(flags)\n\(html)")
        }
    }

    @Test("a text waits for the slow message before it, even one that fails", arguments: [0, 1])
    @MainActor
    func sendsInOrder(_ status: Int) async throws {
        let said = URL.temporaryDirectory.appending(path: "order-\(UUID().uuidString)")
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = send ] || { echo '[]'; exit 0; }
        body=$(cat)
        case "$body" in *slow*) sleep 0.4; echo "$body" >> "\(said.path)"; exit \(status) ;; esac
        echo "$body" >> "\(said.path)"
        """))
        let model = await conversation("1893537901424")
        async let first: Void = model.send(RichText(plain: "slow"))
        while model.pending.isEmpty { await Task.yield() }
        async let second: Void = model.send(RichText(plain: "quick"))
        _ = await (first, second)
        #expect(try String(contentsOf: said, encoding: .utf8) == "<p>slow</p>\n<p>quick</p>\n")
        #expect(model.pending.map { $0.failure != nil } == (status == 0 ? [false, false] : [true, false]))
    }

    @Test("a send that hangs does not hold the chat for ever")
    @MainActor
    func givesUpWaiting() async throws {
        let said = URL.temporaryDirectory.appending(path: "hang-\(UUID().uuidString)")
        pointAt(try standIn("""
        #!/bin/sh
        [ "$2" = send ] || { echo '[]'; exit 0; }
        body=$(cat)
        case "$body" in *stuck*) sleep 2 ;; esac
        echo "$body" >> "\(said.path)"
        """))
        let model = await conversation("1893537901424")
        model.patience = .milliseconds(100)
        async let first: Void = model.send(RichText(plain: "stuck"))
        while model.pending.isEmpty { await Task.yield() }
        async let second: Void = model.send(RichText(plain: "quick"))
        _ = await (first, second)
        #expect(try String(contentsOf: said, encoding: .utf8) == "<p>quick</p>\n<p>stuck</p>\n")
    }

    /// An executable script standing in for the CLI.
    private func standIn(_ body: String) throws -> String {
        let path = URL.temporaryDirectory.appending(path: "cli-\(UUID().uuidString).sh")
        try body.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: path.path
        )
        return path.path
    }
}
