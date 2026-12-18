import AppKit
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite @MainActor struct CommandCompletionTests {
    let path = "teams/t1/commands/autocomplete_suggestions"
    let commands = #"""
    [
        {"Complete":"help","Hint":"[topic]","Description":"Show help"},
        {"Complete":"echo","Suggestion":"echo","Hint":"[message]","Description":"Echo"},
        {"Complete":"Help"},{"Complete":"bad args"},{"Complete":"hidden\nrun"},{"Complete":"/literal"},
        {"Complete":"plug.in/test-command_2"}
    ]
    """#

    @Test func matchesOnlyTheFirstTokenAndValidatesTriggers() {
        #expect(CommandAutocomplete.query(in: "/", cursor: 1)?.prefix == "")
        #expect(CommandAutocomplete.query(in: "  /HE", cursor: 5) == AutocompleteQuery(kind: .command, prefix: "HE", location: 2, length: 3))
        #expect(CommandAutocomplete.query(in: "/echo", cursor: 3) == nil)
        for text in ["//help", "plain /help", "/echo ", "/echo @bob", "/echo\n/other", "/🙂", "/#"] {
            #expect(CommandAutocomplete.query(in: text, cursor: text.utf16.count) == nil)
        }
        #expect(CommandAutocomplete.validTrigger("plug.in/test-command_2"))
        #expect(!CommandAutocomplete.validTrigger(String(repeating: "a", count: 129)))
    }

    @Test func threadFiltersLocallyWithoutTransmittingTypedText() async throws {
        let transport = Fixture.transport()
        transport.on("GET", path, json: commands)
        let workspace = Fixture.workspace(transport: transport)
        let state = workspace.composer(for: ComposerTarget(channelId: "town", rootId: "p1"))
        state.debounce = .zero
        state.userEdited(text: "/", cursor: 1)
        try #require(await eventually { state.hasSuggestions })
        #expect(state.suggestions.map(\.title) == ["/echo", "/help", "/plug.in/test-command_2"])
        #expect(state.suggestions[1].subtitle.contains("[topic]"))
        #expect(state.suggestions[1].subtitle.contains("Show help"))
        state.userEdited(text: "  /HE", cursor: 5)
        #expect(state.suggestions.map(\.replacement) == ["/help"])
        #expect(state.perform(.acceptSuggestion))
        #expect(state.text == "  /help ")
        #expect(state.cursor == 8)
        #expect(!state.hasSuggestions)
        for argument in ["@personal", "~private", ":party", "/other"] {
            state.replaceText("/help " + argument)
            #expect(state.query == nil)
        }
        #expect(transport.requests.count == 1)
        let request = try #require(transport.requests("GET", path).first)
        let url = try #require(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }) == [
            "user_input": "/", "channel_id": "town", "root_id": "p1",
        ])
        #expect(request.httpBody == nil)
    }

    @Test(arguments: [true, false])
    func appKitEnterAndTabCompleteBeforeExecuting(useTab: Bool) async throws {
        let (state, coordinator, editor) = MainComposerViewTests().makeCoordinator()
        let transport = try #require(state.session.client.transport as? RoutedTransport)
        transport.on("GET", path, json: commands)
        transport.on("POST", "commands/execute", json: "{}")
        state.debounce = .zero
        MainComposerViewTests().type("/", into: editor, coordinator: coordinator)
        try #require(await eventually { state.hasSuggestions })
        #expect(coordinator.textView(editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        let selector = useTab ? #selector(NSResponder.insertTab(_:)) : #selector(NSResponder.insertNewline(_:))
        #expect(coordinator.textView(editor, doCommandBy: selector))
        #expect(editor.string == "/help ")
        #expect(editor.selectedRange().location == 6)
        #expect(transport.requests("POST", "commands/execute").isEmpty)
        #expect(coordinator.textView(editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(await eventually { state.text.isEmpty })
        #expect(transport.requests("POST", "commands/execute").count == 1)
    }

    @Test func escapeAndEditingDoNotExecuteOrSuggestCommands() async throws {
        let transport = Fixture.transport()
        transport.on("GET", path, json: commands)
        let state = Fixture.workspace(transport: transport).composer(for: ComposerTarget(channelId: "town"))
        state.debounce = .zero
        state.replaceText("/he")
        try #require(await eventually { state.hasSuggestions })
        let popup = AutocompletePopup(state: state, client: state.session.client)
        #expect(popup.title == "COMMANDS")
        let rep = await MainSnapshot.render(popup, size: CGSize(width: 420, height: 100))
        #expect(MainSnapshot.distinctColors(rep, samples: 48) > 4)
        #expect(state.perform(.dismissSuggestions))
        #expect(!state.hasSuggestions)
        #expect(state.text == "/he")
        state.replaceText("//help")
        #expect(state.query == nil)
        state.beginEditing(try #require(state.session.posts["p4"]))
        state.replaceText("/help")
        #expect(state.query == nil)
        #expect(transport.requests.count == 1)
    }

    @Test func newerPrefixWinsAndLateResultsCannotCrossTeamsOrAccounts() async throws {
        let transport = Fixture.transport()
        transport.on("GET", path, json: commands)
        let gate = GatedTransport(transport, method: "GET", path: path)
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        let session = workspace.session
        session.currentChannelId = "dm-alice"
        let state = workspace.composer(for: ComposerTarget(channelId: "dm-alice"))
        state.debounce = .zero
        state.replaceText("/")
        try #require(await eventually { gate.waitingCount == 1 })
        state.replaceText("/ec")
        gate.releaseOne()
        try #require(await eventually { state.hasSuggestions })
        #expect(state.suggestions.map(\.replacement) == ["/echo"])
        let old = try #require(state.suggestions.first)
        session.currentTeamId = "t2"
        #expect(!state.hasSuggestions)
        state.accept(old)
        #expect(state.text == "/ec")
        transport.on("GET", "teams/t2/commands/autocomplete_suggestions", json: #"[{"Complete":"eclipse"}]"#)
        state.refreshQuery()
        try #require(await eventually { state.hasSuggestions })
        #expect(state.suggestions.map(\.title) == ["/eclipse"])
        session.updateToken("replacement")
        #expect(!state.hasSuggestions)
        session.currentTeamId = "t1"
        state.refreshQuery()
        try #require(await eventually { gate.waitingCount == 1 })
        session.currentChannelId = "town"
        gate.releaseOne()
        #expect(await eventually { transport.requests("GET", path).count == 2 })
        #expect(!state.hasSuggestions)
    }

    @Test(arguments: [ComposerKey.enter, .tab, .escape])
    func keysDuringLookupNeverRunPartialCommands(_ key: ComposerKey) async throws {
        let transport = Fixture.transport()
        transport.on("GET", path, json: commands)
        let gate = GatedTransport(transport, method: "GET", path: path)
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        let state = workspace.composer(for: ComposerTarget(channelId: "town"))
        state.debounce = .zero
        state.replaceText("/he")
        try #require(await eventually { gate.waitingCount == 1 })
        #expect(state.isLoadingCommands)
        #expect(ComposerKeyRouter.command(for: .enter, modifiers: .shift, context: state.keyContext) == .insertNewline)
        #expect(ComposerKeyRouter.command(for: .enter, modifiers: .command, context: state.keyContext) == .send)
        let action = ComposerKeyRouter.command(for: key, modifiers: [], context: state.keyContext)
        #expect(action == (key == .escape ? .dismissSuggestions : .acceptSuggestion))
        #expect(state.perform(action))
        #expect(state.text == "/he")
        gate.releaseOne()
        try #require(await eventually { !state.isLoadingCommands && transport.requests("GET", path).count == 1 })
        #expect(state.text == (key == .escape ? "/he" : "/help "))
        #expect(state.query == nil)
        #expect(!state.hasSuggestions)
        #expect(transport.requests("POST", "commands/execute").isEmpty)
        #expect(transport.requests("POST", "posts").isEmpty)
    }

    @Test func changingThePrefixCancelsDeferredCompletion() async throws {
        let transport = Fixture.transport()
        transport.on("GET", path, json: commands)
        let gate = GatedTransport(transport, method: "GET", path: path)
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        let state = workspace.composer(for: ComposerTarget(channelId: "town"))
        state.debounce = .zero
        state.replaceText("/h")
        try #require(await eventually { gate.waitingCount == 1 })
        #expect(state.perform(.acceptSuggestion))
        state.replaceText("/e")
        gate.releaseOne()
        try #require(await eventually { state.hasSuggestions })
        #expect(state.text == "/e")
        #expect(state.suggestions.map(\.title) == ["/echo"])
    }

    @Test func typingRetriesAfterAFailedLookup() async throws {
        let transport = Fixture.transport()
        transport.on("GET", path, status: 503, json: "{}")
        let state = Fixture.workspace(transport: transport).composer(for: ComposerTarget(channelId: "town"))
        state.debounce = .zero
        state.replaceText("/h")
        try #require(await eventually { !state.isLoadingCommands })
        #expect(!state.hasSuggestions)
        transport.on("GET", path, json: commands)
        state.replaceText("/he")
        try #require(await eventually { state.hasSuggestions })
        #expect(state.suggestions.map(\.title) == ["/help"])
        #expect(transport.requests("GET", path).count == 2)
    }

    @Test func failedLookupLeavesCommandUsableAndPrivate() async throws {
        let transport = Fixture.transport()
        transport.on("GET", path, status: 404, json: "{}")
        transport.on("POST", "commands/execute", json: "{}")
        let state = Fixture.workspace(transport: transport).composer(for: ComposerTarget(channelId: "town"))
        state.debounce = .zero
        state.replaceText("/unknown")
        try #require(await eventually { !transport.requests("GET", path).isEmpty })
        #expect(!state.hasSuggestions)
        #expect(state.canSend)
        #expect(state.session.lastError == nil)
        await state.send()
        #expect(state.text.isEmpty)
        #expect(transport.requests("POST", "commands/execute").count == 1)
        #expect(transport.requests("POST", "posts").isEmpty)
    }
}
