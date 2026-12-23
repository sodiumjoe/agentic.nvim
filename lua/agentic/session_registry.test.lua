---@diagnostic disable: assign-type-mismatch, need-check-nil, undefined-field, duplicate-set-field, invisible
local assert = require("tests.helpers.assert")
local spy = require("tests.helpers.spy")

local session_manager_mock
local session_starter_mock
local agent_instance_mock
local lifecycle_session_registry

describe("agentic.SessionRegistry", function()
    --- @type agentic.SessionRegistry
    local SessionRegistry

    --- @type table Mock for SessionManager module
    --- @type table Mock for ACPHealth module
    local acp_health_mock
    --- @type table Stub for Logger module
    local logger_stub
    --- @type table Mock for Config module
    local config_mock
    --- @type table Mock for DefaultConfig module
    local default_config_mock

    --- @type TestStub|nil
    local ui_select_stub
    --- @type TestStub|nil
    local create_session_stub

    --- Every `hide`/`show` appends here: ordering assertions read one list
    --- instead of comparing per-spy call counts.
    --- @type string[]
    local widget_events = {}

    --- Every `opts` `show` received, in call order. `show_session` is the only
    --- sanctioned cross-tab move (ADR 0008), so its payload is contract:
    --- `focus_prompt` and the add-to-context flags reach the widget verbatim.
    --- @type table[]
    local show_opts = {}

    --- @param visible_tab integer|nil Tab the mock widget reports as visible
    --- @param label string|nil Prefix for this session's `widget_events` entries
    --- @return table mock_session
    local function create_mock_session(visible_tab, label)
        local name = label or "session"

        local session = {
            widget = {
                get_visible_tab_id = function()
                    return visible_tab
                end,
                -- `keep_insert` recorded, not discarded: `show_session` passes
                -- `true` on both hide paths so a show can follow in the same tick
                -- without `stopinsert` latching past it.
                hide = function(_self, keep_insert)
                    widget_events[#widget_events + 1] = name
                        .. (keep_insert and ":hide(keep)" or ":hide")
                end,
                show = function(_self, opts)
                    widget_events[#widget_events + 1] = name .. ":show"
                    show_opts[#show_opts + 1] = { name = name, opts = opts }
                end,
                find_first_non_widget_window = function()
                    return vim.api.nvim_get_current_win()
                end,
            },
            destroy = function() end,
            prepare_start = function(self, spec)
                self.start_spec = spec
                self.key_during_start = self.session_key
                return {}
            end,
            complete_start = function() end,
            on_session_ready = function(self, on_ready, on_failure)
                self._ready_callbacks = self._ready_callbacks or {}
                self._failure_callbacks = self._failure_callbacks or {}
                self._ready_callbacks[#self._ready_callbacks + 1] = on_ready
                self._failure_callbacks[#self._failure_callbacks + 1] =
                    on_failure
            end,
            is_mock = true,
        }

        return session
    end

    session_manager_mock = {
        new = function()
            return create_mock_session()
        end,
    }

    session_starter_mock = {
        start = function(_agent, spec, prepare_handlers, callback)
            prepare_handlers(function()
                return spec.kind == "load"
            end)
            local attempt = {
                spec = spec,
                callback = callback,
                cancelled = false,
            }

            function attempt:has_session_id(session_id)
                return self.spec.kind == "load"
                    and self.spec.session_id == session_id
            end

            function attempt:is_replaying()
                return self.spec.kind == "load"
            end

            function attempt:cancel()
                self.cancelled = true
                vim.schedule(function()
                    self.callback(nil, {
                        code = -32800,
                        message = "Session startup cancelled",
                    })
                end)
            end

            return attempt
        end,
    }

    acp_health_mock = {
        check_configured_provider = function()
            return true
        end,
        get_default_provider_names = function()
            return {}
        end,
        is_command_available = function()
            return false
        end,
    }

    logger_stub = {
        debug = function() end,
        notify = function() end,
    }

    config_mock = {
        provider = "claude-acp",
        acp_providers = {
            ["claude-acp"] = { command = "claude-code-acp" },
            ["gemini-acp"] = { command = "gemini" },
        },
        provider_switcher = {
            hide_unhealthy_providers = true,
        },
    }

    default_config_mock = {
        provider = "claude-acp",
    }

    agent_instance_mock = {
        get_instance = function()
            return { provider_config = { name = "Test" } }
        end,
    }

    local original_loaded = {
        ["agentic.config"] = package.loaded["agentic.config"],
        ["agentic.config_default"] = package.loaded["agentic.config_default"],
        ["agentic.acp.acp_health"] = package.loaded["agentic.acp.acp_health"],
        ["agentic.acp.agent_instance"] = package.loaded["agentic.acp.agent_instance"],
        ["agentic.utils.logger"] = package.loaded["agentic.utils.logger"],
        ["agentic.session_manager"] = package.loaded["agentic.session_manager"],
        ["agentic.session_starter"] = package.loaded["agentic.session_starter"],
        ["agentic.session_registry"] = package.loaded["agentic.session_registry"],
    }

    package.loaded["agentic.config"] = config_mock
    package.loaded["agentic.config_default"] = default_config_mock
    package.loaded["agentic.acp.acp_health"] = acp_health_mock
    package.loaded["agentic.acp.agent_instance"] = agent_instance_mock
    package.loaded["agentic.utils.logger"] = logger_stub
    package.loaded["agentic.session_manager"] = session_manager_mock
    package.loaded["agentic.session_starter"] = session_starter_mock
    package.loaded["agentic.session_registry"] = nil

    SessionRegistry = require("agentic.session_registry")
    lifecycle_session_registry = SessionRegistry

    for key, value in pairs(original_loaded) do
        package.loaded[key] = value
    end

    before_each(function()
        vim.t.agentic_last_session_key = nil
        config_mock.settings = { new_session_per_tab = true }
        widget_events = {}
        show_opts = {}
        create_session_stub = nil
        package.loaded["agentic.session_manager"] = session_manager_mock
        package.loaded["agentic.session_starter"] = session_starter_mock

        acp_health_mock.check_configured_provider = function()
            return true
        end
        acp_health_mock.get_default_provider_names = function()
            return {}
        end
        acp_health_mock.is_command_available = function()
            return false
        end
        agent_instance_mock.get_instance = function()
            return { provider_config = { name = "Test" } }
        end

        config_mock.provider = "claude-acp"
        config_mock.acp_providers = {
            ["claude-acp"] = { command = "claude-code-acp" },
            ["gemini-acp"] = { command = "gemini" },
        }
        config_mock.provider_switcher = {
            hide_unhealthy_providers = true,
        }
        default_config_mock.provider = "claude-acp"

        session_manager_mock.new = function()
            return create_mock_session()
        end

        logger_stub.debug = function() end
        logger_stub.notify = function() end
    end)

    after_each(function()
        vim.t.agentic_last_session_key = nil
        if SessionRegistry and SessionRegistry.sessions then
            for k in pairs(SessionRegistry.sessions) do
                SessionRegistry.sessions[k] = nil
            end
            SessionRegistry._next_id = 0
            SessionRegistry._most_recent = nil
            SessionRegistry._previous_most_recent = nil
            SessionRegistry._start_attempts = {}
        end

        package.loaded["agentic.session_manager"] =
            original_loaded["agentic.session_manager"]
        package.loaded["agentic.session_starter"] =
            original_loaded["agentic.session_starter"]
        package.loaded["agentic.config"] = original_loaded["agentic.config"]
        package.loaded["agentic.config_default"] =
            original_loaded["agentic.config_default"]
        package.loaded["agentic.acp.acp_health"] =
            original_loaded["agentic.acp.acp_health"]
        package.loaded["agentic.acp.agent_instance"] =
            original_loaded["agentic.acp.agent_instance"]
        package.loaded["agentic.utils.logger"] =
            original_loaded["agentic.utils.logger"]

        if ui_select_stub then
            ui_select_stub:revert()
            ui_select_stub = nil
        end
        if create_session_stub then
            create_session_stub:revert()
            create_session_stub = nil
        end
    end)

    describe(
        "returns only registered sessions without changing recency",
        function()
            it(
                "returns the registered session without changing recency or placement",
                function()
                    local current_tab = vim.api.nvim_get_current_tabpage()
                    local target = create_mock_session(current_tab)
                    local most_recent = create_mock_session()
                    local previous_most_recent = create_mock_session()
                    target.session_key = 7
                    SessionRegistry.sessions[7] = target
                    SessionRegistry._most_recent = most_recent
                    SessionRegistry._previous_most_recent = previous_most_recent

                    local resolved = SessionRegistry.get(7)

                    assert.is_true(resolved == target)
                    assert.equal(most_recent, SessionRegistry._most_recent)
                    assert.equal(
                        previous_most_recent,
                        SessionRegistry._previous_most_recent
                    )
                    assert.same({}, widget_events)
                end
            )

            it(
                "returns nil for an unknown key without creating a session",
                function()
                    create_session_stub = spy.stub(SessionRegistry, "create")

                    assert.is_nil(SessionRegistry.get(9999))
                    assert.spy(create_session_stub).was.called(0)
                end
            )
        end
    )

    describe(
        "creating sessions assigns keys and preserves provider state",
        function()
            it("assigns incrementing session keys", function()
                local first = SessionRegistry.create()
                local second = SessionRegistry.create()

                assert.equal(1, first.session_key)
                assert.equal(2, second.session_key)
                assert.equal(first, SessionRegistry.sessions[1])
                assert.equal(second, SessionRegistry.sessions[2])
            end)

            it("is additive: both sessions remain listed", function()
                SessionRegistry.create()
                SessionRegistry.create()

                local sessions = SessionRegistry.list()

                assert.equal(2, #sessions)
                assert.same({ 1, 2 }, {
                    sessions[1].session_key,
                    sessions[2].session_key,
                })
            end)

            it(
                "returns nil and stores nothing when provider not configured",
                function()
                    agent_instance_mock.get_instance = function()
                        return nil
                    end

                    assert.is_nil(SessionRegistry.create())
                    assert.equal(0, #SessionRegistry.list())
                end
            )

            it(
                "returns nil and stores nothing when SessionManager:new returns nil",
                function()
                    session_manager_mock.new = function()
                        return nil
                    end

                    assert.is_nil(SessionRegistry.create())
                    assert.equal(0, #SessionRegistry.list())
                end
            )

            it(
                "tells the /new replacement which session it replaces",
                function()
                    local on_new_session
                    session_manager_mock.new = function(
                        _self,
                        _agent,
                        _provider_name,
                        callback
                    )
                        on_new_session = callback
                        return create_mock_session()
                    end
                    SessionRegistry.create()

                    local current = {
                        agent = {},
                        provider_name = "claude-acp",
                        session_id = "current-session-id",
                    }
                    local lifecycle_stub =
                        spy.stub(SessionRegistry, "choose_session_lifecycle")
                    lifecycle_stub:invokes(
                        function(_current, _prompt, on_choice)
                            on_choice(true)
                        end
                    )
                    local replace_stub = spy.stub(SessionRegistry, "replace")

                    on_new_session(current)

                    lifecycle_stub:revert()
                    local replace_call = replace_stub.calls[1]
                    replace_stub:revert()
                    assert.equal(current, replace_call[1])
                    assert.same({
                        kind = "new",
                        source_session_id = "current-session-id",
                    }, replace_call[3])
                end
            )

            it(
                "passes the requested provider without changing the global",
                function()
                    local provider_during_new

                    session_manager_mock.new = function(
                        _self,
                        _agent,
                        provider_name
                    )
                        provider_during_new = provider_name
                        return create_mock_session()
                    end

                    SessionRegistry.create("gemini-acp")

                    assert.equal("gemini-acp", provider_during_new)
                    assert.equal("claude-acp", config_mock.provider)
                end
            )

            it(
                "resolves the requested provider through AgentInstance",
                function()
                    local resolved_provider
                    agent_instance_mock.get_instance = function(provider_name)
                        resolved_provider = provider_name
                        return nil
                    end

                    local session = SessionRegistry.create("gemini-acp")

                    assert.is_nil(session)
                    assert.equal("gemini-acp", resolved_provider)
                    assert.equal("claude-acp", config_mock.provider)
                    assert.equal(0, #SessionRegistry.list())
                end
            )

            it("leaves the global provider alone with no argument", function()
                local provider_during_new

                session_manager_mock.new = function()
                    provider_during_new = config_mock.provider
                    return create_mock_session()
                end

                SessionRegistry.create()

                assert.equal("claude-acp", provider_during_new)
                assert.equal("claude-acp", config_mock.provider)
            end)

            -- `AgentInstance.get_instance` raises for an unconfigured provider; an
            -- unprotected borrow would abandon the global on the requested provider.
            it("restores the global provider when new raises", function()
                session_manager_mock.new = function()
                    error("no provider configuration")
                end

                assert.is_nil(SessionRegistry.create("gemini-acp"))
                assert.equal("claude-acp", config_mock.provider)
            end)

            it(
                "assigns the key only after SessionManager:new returns",
                function()
                    local previous = create_mock_session()
                    SessionRegistry.sessions[99] = previous
                    SessionRegistry._most_recent = previous

                    local key_during_new = "unset"
                    local most_recent_during_new = nil

                    session_manager_mock.new = function()
                        local created = create_mock_session()
                        key_during_new = created.session_key
                        most_recent_during_new = SessionRegistry._most_recent
                        return created
                    end

                    local session = SessionRegistry.create()

                    assert.is_nil(key_during_new)
                    assert.equal(previous, most_recent_during_new)
                    assert.equal(1, session.session_key)
                end
            )
        end
    )

    describe("resolve_or_create", function()
        it(
            "prefers the session visible in the current tab over _most_recent",
            function()
                local current_tab = vim.api.nvim_get_current_tabpage()
                local hidden = create_mock_session()
                local visible = create_mock_session(current_tab)
                hidden.session_key = 1
                visible.session_key = 2

                SessionRegistry.sessions[1] = hidden
                SessionRegistry.sessions[2] = visible
                SessionRegistry._most_recent = hidden

                assert.equal(visible, SessionRegistry.resolve_or_create())

                -- The cursor moves too, not just the return value. `current()`
                -- reads it when no session is visible here, so a cursor left on
                -- `hidden` would answer the next prompt after a tab switch.
                assert.equal(visible, SessionRegistry._most_recent)
                assert.equal(hidden, SessionRegistry._previous_most_recent)
            end
        )

        it("returns _most_recent when tab-local lookup is disabled", function()
            config_mock.settings.new_session_per_tab = false
            local first = create_mock_session()
            local second = create_mock_session()
            first.session_key = 1
            second.session_key = 2

            SessionRegistry.sessions[1] = first
            SessionRegistry.sessions[2] = second
            SessionRegistry._most_recent = second

            assert.equal(second, SessionRegistry.resolve_or_create())
        end)

        it("creates a session when the registry is empty", function()
            local session = SessionRegistry.resolve_or_create()

            assert.is_not_nil(session)
            assert.equal(1, session.session_key)
            assert.equal(session, SessionRegistry.sessions[1])
        end)

        it("reuses the session it created on the next resolve", function()
            local first = SessionRegistry.resolve_or_create()
            local second = SessionRegistry.resolve_or_create()

            assert.equal(first, second)
            assert.equal(1, #SessionRegistry.list())
        end)

        it(
            "creates a session when _most_recent is no longer registered",
            function()
                local stale = create_mock_session()
                stale.session_key = 7
                SessionRegistry._most_recent = stale

                local session = SessionRegistry.resolve_or_create()

                assert.are_not.equal(stale, session)
                assert.equal(1, session.session_key)
            end
        )

        it(
            "never creates when a session is visible in the current tab",
            function()
                local current_tab = vim.api.nvim_get_current_tabpage()
                local visible = create_mock_session(current_tab)
                visible.session_key = 7
                SessionRegistry.sessions[7] = visible

                local new_spy = spy.new(function() end)
                session_manager_mock.new = new_spy

                assert.equal(visible, SessionRegistry.resolve_or_create())
                assert.spy(new_spy).was.called(0)
            end
        )

        it("invokes the callback with the resolved session", function()
            local current_tab = vim.api.nvim_get_current_tabpage()
            local visible = create_mock_session(current_tab)
            SessionRegistry.sessions[1] = visible

            local received = nil
            SessionRegistry.resolve_or_create(function(session)
                received = session
            end)

            assert.equal(visible, received)
        end)

        it("reports callback errors through Logger.notify", function()
            local current_tab = vim.api.nvim_get_current_tabpage()
            SessionRegistry.sessions[1] = create_mock_session(current_tab)

            local notify_spy = spy.new(function() end)
            logger_stub.notify = notify_spy

            assert.has_no_errors(function()
                SessionRegistry.resolve_or_create(function()
                    error("callback boom")
                end)
            end)

            assert.spy(notify_spy).was.called(1)
        end)
    end)

    -- Restoring an already-live ACP session ID must show that session, not build
    -- a second manager: `ACPClient.subscribers` is keyed by ACP session ID, so
    -- the second manager steals the first one's updates.
    describe("find_by_acp_session_id", function()
        it("finds the live session holding the ACP id", function()
            --- @type agentic.acp.ACPClient
            ---@diagnostic disable-next-line: missing-fields
            local agent = {}
            local other = create_mock_session()
            local match = create_mock_session()
            other.session_key = 1
            other.session_id = "acp-other"
            other.agent = agent
            match.session_key = 2
            match.session_id = "acp-match"
            match.agent = agent
            SessionRegistry.sessions[1] = other
            SessionRegistry.sessions[2] = match

            assert.equal(
                match,
                SessionRegistry.find_by_acp_session_id("acp-match", agent)
            )
        end)

        it("returns nil for an id no live session holds", function()
            --- @type agentic.acp.ACPClient
            ---@diagnostic disable-next-line: missing-fields
            local agent = {}
            local session = create_mock_session()
            session.session_key = 1
            session.session_id = "acp-1"
            session.agent = agent
            SessionRegistry.sessions[1] = session

            assert.is_nil(
                SessionRegistry.find_by_acp_session_id("acp-2", agent)
            )
        end)

        it("ignores sessions with no ACP id yet", function()
            --- @type agentic.acp.ACPClient
            ---@diagnostic disable-next-line: missing-fields
            local agent = {}
            local session = create_mock_session()
            session.session_key = 1
            session.agent = agent
            SessionRegistry.sessions[1] = session

            assert.is_nil(
                SessionRegistry.find_by_acp_session_id("acp-1", agent)
            )
        end)

        it("finds a session loading the ACP id", function()
            --- @type agentic.acp.ACPClient
            ---@diagnostic disable-next-line: missing-fields
            local agent = {}
            local session = create_mock_session()
            session.session_key = 1
            session.agent = agent
            SessionRegistry.sessions[1] = session
            SessionRegistry._start_attempts[session] = {
                has_session_id = function(_, session_id)
                    return session_id == "acp-1"
                end,
            }

            assert.equal(
                session,
                SessionRegistry.find_by_acp_session_id("acp-1", agent)
            )
        end)

        it("restricts the ACP id lookup to one provider client", function()
            --- @type agentic.acp.ACPClient
            ---@diagnostic disable-next-line: missing-fields
            local requested_agent = {}
            --- @type agentic.acp.ACPClient
            ---@diagnostic disable-next-line: missing-fields
            local other_agent = {}
            local wrong_provider = create_mock_session()
            wrong_provider.session_key = 1
            wrong_provider.session_id = "shared-id"
            wrong_provider.agent = other_agent
            local match = create_mock_session()
            match.session_key = 2
            match.session_id = "shared-id"
            match.agent = requested_agent
            SessionRegistry.sessions[1] = wrong_provider
            SessionRegistry.sessions[2] = match

            assert.equal(
                match,
                SessionRegistry.find_by_acp_session_id(
                    "shared-id",
                    requested_agent
                )
            )
        end)
    end)

    describe(
        "new session prompts keep or destroy the current session",
        function()
            before_each(function()
                ui_select_stub = spy.stub(vim.ui, "select")
            end)

            --- @return TestStub stub
            local function get_select_stub()
                return ui_select_stub --[[@as TestStub]]
            end

            it("creates directly when no current session exists", function()
                local select_stub = get_select_stub()

                SessionRegistry.create_with_current_session_guard(
                    function() end
                )

                assert.spy(select_stub).was.called(0)
                assert.equal(1, vim.tbl_count(SessionRegistry.sessions))
            end)

            it("offers to keep or destroy the current session", function()
                local current = SessionRegistry.resolve_or_create()
                local select_stub = get_select_stub()

                SessionRegistry.create_with_current_session_guard(
                    function() end
                )

                assert.spy(select_stub).was.called(1)
                assert.equal(1, vim.tbl_count(SessionRegistry.sessions))

                local items = select_stub.calls[1][1]
                assert.same({
                    "Keep current session in the background",
                    "Destroy current session",
                }, items)

                local on_choice = select_stub.calls[1][3]
                on_choice(nil)

                assert.equal(current, SessionRegistry.current())
                assert.equal(1, vim.tbl_count(SessionRegistry.sessions))
            end)

            it("keeps the current session when creating another", function()
                local current = SessionRegistry.resolve_or_create()
                local select_stub = get_select_stub()

                SessionRegistry.create_with_current_session_guard(
                    function() end
                )

                assert.spy(select_stub).was.called(1)
                local items = select_stub.calls[1][1]
                local on_choice = select_stub.calls[1][3]
                on_choice(items[1])

                assert.equal(
                    current,
                    SessionRegistry.sessions[current.session_key]
                )
                assert.equal(2, vim.tbl_count(SessionRegistry.sessions))
            end)

            it(
                "destroys the current session only after the target is ready",
                function()
                    local current = SessionRegistry.resolve_or_create()
                    local select_stub = get_select_stub()
                    local target

                    SessionRegistry.create_with_current_session_guard(
                        function(session)
                            target = session
                        end
                    )

                    assert.spy(select_stub).was.called(1)
                    local items = select_stub.calls[1][1]
                    local on_choice = select_stub.calls[1][3]
                    on_choice(items[2])

                    assert.equal(
                        current,
                        SessionRegistry.get(current.session_key)
                    )
                    assert.equal(2, vim.tbl_count(SessionRegistry.sessions))

                    for _, callback in ipairs(target._ready_callbacks) do
                        callback(target)
                    end

                    assert.is_nil(SessionRegistry.get(current.session_key))
                    assert.equal(1, vim.tbl_count(SessionRegistry.sessions))
                end
            )

            -- Committing before the prompt left the provider switched with no session
            -- created, so the NEXT `new_session` silently used the wrong one.
            it(
                "does not commit the provider when the prompt is cancelled",
                function()
                    SessionRegistry.resolve_or_create()
                    local select_stub = get_select_stub()

                    SessionRegistry.create_with_current_session_guard(
                        function() end,
                        "gemini-acp"
                    )

                    local on_choice = select_stub.calls[1][3]
                    on_choice(nil)

                    assert.equal("claude-acp", config_mock.provider)
                    assert.equal(1, vim.tbl_count(SessionRegistry.sessions))
                end
            )

            it(
                "keeps the configured provider once creation proceeds",
                function()
                    SessionRegistry.resolve_or_create()
                    local select_stub = get_select_stub()

                    SessionRegistry.create_with_current_session_guard(
                        function() end,
                        "gemini-acp"
                    )

                    assert.equal("claude-acp", config_mock.provider)

                    local items = select_stub.calls[1][1]
                    local on_choice = select_stub.calls[1][3]
                    on_choice(items[1])

                    assert.equal("claude-acp", config_mock.provider)
                    assert.equal(2, vim.tbl_count(SessionRegistry.sessions))
                end
            )

            it(
                "keeps the configured provider when there is nothing to guard",
                function()
                    SessionRegistry.create_with_current_session_guard(
                        function() end,
                        "gemini-acp"
                    )

                    assert.equal("claude-acp", config_mock.provider)
                    assert.equal(1, vim.tbl_count(SessionRegistry.sessions))
                end
            )

            -- `current` is captured BEFORE the async `vim.ui.select`, so switching
            -- sessions while the prompt is open leaves the closure holding a key the
            -- user is no longer looking at. "Destroy current" destroys THAT one.
            it("destroys the key captured before the prompt opened", function()
                local captured = SessionRegistry.resolve_or_create()
                local select_stub = get_select_stub()
                local target

                SessionRegistry.create_with_current_session_guard(
                    function(session)
                        target = session
                    end
                )

                local switched_to = SessionRegistry.create()
                SessionRegistry.set_most_recent(switched_to.session_key)
                assert.equal(switched_to, SessionRegistry.current())

                local items = select_stub.calls[1][1]
                local on_choice = select_stub.calls[1][3]
                on_choice(items[2])

                assert.equal(
                    captured,
                    SessionRegistry.get(captured.session_key)
                )
                for _, callback in ipairs(target._ready_callbacks) do
                    callback(target)
                end

                assert.is_nil(SessionRegistry.sessions[captured.session_key])
                assert.equal(
                    switched_to,
                    SessionRegistry.sessions[switched_to.session_key]
                )
            end)

            it(
                "keeps the current session when replacement creation fails",
                function()
                    local current = SessionRegistry.resolve_or_create()
                    create_session_stub = spy.stub(SessionRegistry, "create")
                    create_session_stub:returns(nil)
                    local select_stub = get_select_stub()

                    SessionRegistry.create_with_current_session_guard(
                        function() end
                    )

                    local items = select_stub.calls[1][1]
                    local on_choice = select_stub.calls[1][3]
                    on_choice(items[2])

                    assert.equal(
                        current,
                        SessionRegistry.sessions[current.session_key]
                    )
                    assert.equal(1, vim.tbl_count(SessionRegistry.sessions))
                end
            )

            it(
                "does not commit the requested provider when creation fails",
                function()
                    SessionRegistry.resolve_or_create()
                    create_session_stub = spy.stub(SessionRegistry, "create")
                    create_session_stub:returns(nil)
                    local select_stub = get_select_stub()

                    SessionRegistry.create_with_current_session_guard(
                        function() end,
                        "gemini-acp"
                    )

                    local items = select_stub.calls[1][1]
                    local on_choice = select_stub.calls[1][3]
                    on_choice(items[1])

                    assert
                        .spy(create_session_stub).was
                        .called_with("gemini-acp", { kind = "new" })
                    assert.equal("claude-acp", config_mock.provider)
                    assert.equal(1, vim.tbl_count(SessionRegistry.sessions))
                end
            )
        end
    )

    describe("destroy", function()
        it("removes the key and destroys the session once", function()
            local session = create_mock_session()
            local destroy_spy = spy.new(function() end)
            session.destroy = destroy_spy
            SessionRegistry.sessions[3] = session

            SessionRegistry.destroy(3)

            assert.is_nil(SessionRegistry.sessions[3])
            assert.spy(destroy_spy).was.called(1)
        end)

        it("repoints _most_recent at the lowest remaining key", function()
            local gone = create_mock_session()
            local kept = create_mock_session()
            gone.session_key = 1
            kept.session_key = 2
            SessionRegistry.sessions[1] = gone
            SessionRegistry.sessions[2] = kept
            SessionRegistry._most_recent = gone

            SessionRegistry.destroy(1)

            assert.equal(kept, SessionRegistry._most_recent)
        end)

        -- `_previous_most_recent` is PREFERRED over the ascending-key fallback:
        -- `list()` pushes it second, and the destroyed `_most_recent` no longer
        -- answers `registered`, so the displaced session becomes `list()[1]`.
        -- The test above cannot reach this branch — it assigns `_most_recent`
        -- directly, leaving `_previous_most_recent` nil.
        it("prefers _previous_most_recent over the lowest key", function()
            local lowest = create_mock_session()
            local displaced = create_mock_session()
            local gone = create_mock_session()
            lowest.session_key = 1
            displaced.session_key = 2
            gone.session_key = 3
            SessionRegistry.sessions[1] = lowest
            SessionRegistry.sessions[2] = displaced
            SessionRegistry.sessions[3] = gone

            -- `gone` pushes `displaced` out of `_most_recent`
            SessionRegistry.set_most_recent(2)
            SessionRegistry.set_most_recent(3)
            assert.equal(displaced, SessionRegistry._previous_most_recent)

            SessionRegistry.destroy(3)

            assert.equal(displaced, SessionRegistry._most_recent)
            assert.equal(lowest, SessionRegistry.sessions[1])
        end)

        it("clears _most_recent when the last session is destroyed", function()
            local only = create_mock_session()
            only.session_key = 1
            SessionRegistry.sessions[1] = only
            SessionRegistry._most_recent = only

            SessionRegistry.destroy(1)

            assert.is_nil(SessionRegistry._most_recent)
        end)

        it(
            "clears _previous_most_recent when the last session is destroyed",
            function()
                local only = create_mock_session()
                only.session_key = 1
                SessionRegistry.sessions[1] = only
                SessionRegistry.set_most_recent(1)

                SessionRegistry.destroy(1)

                -- The repoint plants the corpse: it writes the outgoing
                -- `_most_recent` — just destroyed — into `_previous_most_recent`,
                -- pinning its whole object graph.
                assert.is_nil(SessionRegistry._most_recent)
                assert.is_nil(SessionRegistry._previous_most_recent)
            end
        )

        it(
            "clears _previous_most_recent when that session is destroyed",
            function()
                local displaced = create_mock_session()
                local current = create_mock_session()
                displaced.session_key = 1
                current.session_key = 2
                SessionRegistry.sessions[1] = displaced
                SessionRegistry.sessions[2] = current
                SessionRegistry.set_most_recent(1)
                SessionRegistry.set_most_recent(2)

                SessionRegistry.destroy(1)

                assert.equal(current, SessionRegistry._most_recent)
                assert.is_nil(SessionRegistry._previous_most_recent)
            end
        )

        it("leaves _most_recent alone when another key is destroyed", function()
            local kept = create_mock_session()
            local other = create_mock_session()
            kept.session_key = 1
            other.session_key = 2
            SessionRegistry.sessions[1] = kept
            SessionRegistry.sessions[2] = other
            SessionRegistry._most_recent = kept

            SessionRegistry.destroy(2)

            assert.equal(kept, SessionRegistry._most_recent)
        end)

        it("is a no-op for an unknown key and does not raise", function()
            assert.has_no_errors(function()
                SessionRegistry.destroy(42)
            end)
        end)

        -- `WindowDecoration.refresh_buffer_names` re-derives surviving widgets'
        -- buffer names from the LIVE session count. Destroy is the only funnel
        -- every route reaches (`destroy_current`, `Agentic.destroy_session`, the
        -- new-session guard, session restore), so the call belongs here, not in
        -- `ChatWidget:destroy`.
        it("refreshes buffer names after the session is removed", function()
            --- @type integer|nil
            local observed_session_count = nil

            local window_decoration_stub = {
                refresh_buffer_names = function()
                    -- Read INSIDE the callback: that is what makes the ordering
                    -- load-bearing. A call before the `sessions` removal would
                    -- observe 2 here, not 1.
                    observed_session_count =
                        vim.tbl_count(SessionRegistry.sessions)
                end,
            }
            local previous = package.loaded["agentic.ui.window_decoration"]
            package.loaded["agentic.ui.window_decoration"] =
                window_decoration_stub

            local gone = create_mock_session()
            local kept = create_mock_session()
            gone.session_key = 1
            kept.session_key = 2
            SessionRegistry.sessions[1] = gone
            SessionRegistry.sessions[2] = kept

            SessionRegistry.destroy(1)

            package.loaded["agentic.ui.window_decoration"] = previous

            assert.equal(1, observed_session_count)
        end)

        it("removes the key even when session:destroy raises", function()
            local session = create_mock_session()
            session.destroy = function()
                error("destroy failed")
            end
            SessionRegistry.sessions[5] = session

            assert.has_no_errors(function()
                SessionRegistry.destroy(5)
            end)
            assert.is_nil(SessionRegistry.sessions[5])
        end)

        it("destroys the session visible in the current tab", function()
            local current_tab = vim.api.nvim_get_current_tabpage()
            local hidden = create_mock_session()
            local visible = create_mock_session(current_tab)
            hidden.session_key = 1
            visible.session_key = 2
            SessionRegistry.sessions[1] = hidden
            SessionRegistry.sessions[2] = visible
            SessionRegistry._most_recent = hidden

            SessionRegistry.destroy_current()

            assert.equal(hidden, SessionRegistry.sessions[1])
            assert.is_nil(SessionRegistry.sessions[2])
        end)

        it("keeps the most recent session when none is visible", function()
            local first = create_mock_session()
            local second = create_mock_session()
            first.session_key = 1
            second.session_key = 2
            SessionRegistry.sessions[1] = first
            SessionRegistry.sessions[2] = second
            SessionRegistry._most_recent = second

            SessionRegistry.destroy_current()

            assert.equal(first, SessionRegistry.sessions[1])
            assert.equal(second, SessionRegistry.sessions[2])
        end)

        it("destroys nothing when current cannot resolve", function()
            local first = create_mock_session()
            local second = create_mock_session()
            first.session_key = 1
            second.session_key = 2
            SessionRegistry.sessions[1] = first
            SessionRegistry.sessions[2] = second
            local stale = create_mock_session()
            stale.session_key = 99
            SessionRegistry._most_recent = stale

            SessionRegistry.destroy_current()

            assert.equal(first, SessionRegistry.sessions[1])
            assert.equal(second, SessionRegistry.sessions[2])
        end)
    end)

    describe("list", function()
        it("puts _most_recent first, then ascending keys", function()
            local first = create_mock_session()
            local second = create_mock_session()
            local third = create_mock_session()
            first.session_key = 1
            second.session_key = 2
            third.session_key = 3
            SessionRegistry.sessions[1] = first
            SessionRegistry.sessions[2] = second
            SessionRegistry.sessions[3] = third
            SessionRegistry._most_recent = second

            local sessions = SessionRegistry.list()

            assert.equal(3, #sessions)
            assert.equal(second, sessions[1])
            assert.equal(first, sessions[2])
            assert.equal(third, sessions[3])
        end)

        it("puts the session _most_recent displaced second", function()
            -- Recency, not ascending key. Every path that shows a session
            -- repoints `_most_recent` BEFORE its widget's first `show`, so
            -- `ChatWidget:_inherited_size` finds itself at `list[1]` with no size
            -- and takes the donor from `list[2]`.
            local first = create_mock_session()
            local second = create_mock_session()
            local third = create_mock_session()
            first.session_key = 1
            second.session_key = 2
            third.session_key = 3
            SessionRegistry.sessions[1] = first
            SessionRegistry.sessions[2] = second
            SessionRegistry.sessions[3] = third
            SessionRegistry.set_most_recent(2)
            SessionRegistry.set_most_recent(3)

            local sessions = SessionRegistry.list()

            assert.equal(3, #sessions)
            assert.equal(third, sessions[1])
            assert.equal(second, sessions[2])
            assert.equal(first, sessions[3])
        end)

        it("orders by ascending key when _most_recent is nil", function()
            local first = create_mock_session()
            local second = create_mock_session()
            SessionRegistry.sessions[2] = second
            SessionRegistry.sessions[1] = first

            local sessions = SessionRegistry.list()

            assert.equal(first, sessions[1])
            assert.equal(second, sessions[2])
        end)

        it(
            "omits a stale _most_recent alongside registered sessions",
            function()
                local kept = create_mock_session()
                local stale = create_mock_session()
                kept.session_key = 1
                stale.session_key = 9
                SessionRegistry.sessions[1] = kept
                SessionRegistry._most_recent = stale

                local sessions = SessionRegistry.list()

                assert.equal(1, #sessions)
                assert.equal(kept, sessions[1])
            end
        )

        it("returns an empty list for an empty registry", function()
            assert.equal(0, #SessionRegistry.list())
        end)
    end)

    describe("show_session", function()
        local test_tab
        local test_bufnr
        local original_tab

        before_each(function()
            original_tab = vim.api.nvim_get_current_tabpage()
            vim.cmd("tabnew")
            test_tab = vim.api.nvim_get_current_tabpage()
            test_bufnr = vim.api.nvim_get_current_buf()
        end)

        after_each(function()
            if vim.api.nvim_tabpage_is_valid(test_tab) then
                vim.api.nvim_set_current_tabpage(test_tab)
                vim.cmd("tabclose!")
            end
            vim.api.nvim_set_current_tabpage(original_tab)
            if vim.api.nvim_buf_is_valid(test_bufnr) then
                vim.api.nvim_buf_delete(test_bufnr, { force = true })
            end
        end)

        it("hides the outgoing session before showing the target", function()
            local current_tab = vim.api.nvim_get_current_tabpage()
            local outgoing = create_mock_session(current_tab, "outgoing")
            local target = create_mock_session(nil, "target")
            outgoing.session_key = 1
            target.session_key = 2
            SessionRegistry.sessions[1] = outgoing
            SessionRegistry.sessions[2] = target

            SessionRegistry.show_session(2)

            -- Order is the contract: `ChatWidget:hide` captures the outgoing size,
            -- which the incoming widget's first `show` reads back.
            assert.same({ "outgoing:hide(keep)", "target:show" }, widget_events)
            assert.equal(target, SessionRegistry._most_recent)
        end)

        it(
            "does not hide a target already visible in the current tab",
            function()
                local current_tab = vim.api.nvim_get_current_tabpage()
                local target = create_mock_session(current_tab, "target")
                target.session_key = 1
                SessionRegistry.sessions[1] = target

                SessionRegistry.show_session(1)

                assert.same({ "target:show" }, widget_events)
            end
        )

        it("hides a target visible in another tab before showing it", function()
            local other_tab = vim.api.nvim_get_current_tabpage() + 1
            local target = create_mock_session(other_tab, "target")
            target.session_key = 1
            SessionRegistry.sessions[1] = target

            SessionRegistry.show_session(1)

            -- At most one tab per session: the widget moves, it is not cloned.
            assert.same({ "target:hide(keep)", "target:show" }, widget_events)
        end)

        it("forwards opts to the target widget verbatim", function()
            local target = create_mock_session(nil, "target")
            target.session_key = 1
            SessionRegistry.sessions[1] = target

            -- `apply_provider_switch` relies on `focus_prompt = false` surviving
            -- the hop: the focus hop inside `show_layout` would otherwise drag
            -- the cursor into the anchor window's tabpage.
            local opts = { focus_prompt = false, auto_add_to_context = false }
            SessionRegistry.show_session(1, opts)

            assert.equal(1, #show_opts)
            assert.equal("target", show_opts[1].name)
            assert.equal(opts, show_opts[1].opts)
        end)

        it("passes nil opts through when the caller gave none", function()
            local target = create_mock_session(nil, "target")
            target.session_key = 1
            SessionRegistry.sessions[1] = target

            SessionRegistry.show_session(1)

            assert.equal(1, #show_opts)
            assert.is_nil(show_opts[1].opts)
        end)

        it("is a no-op for an unknown key", function()
            local current_tab = vim.api.nvim_get_current_tabpage()
            local visible = create_mock_session(current_tab, "visible")
            visible.session_key = 1
            SessionRegistry.sessions[1] = visible

            assert.has_no_errors(function()
                SessionRegistry.show_session(42)
            end)

            -- The early return precedes the eviction sweep, so a bad key cannot
            -- hide the session the user is looking at.
            assert.same({}, widget_events)
            assert.is_nil(SessionRegistry._most_recent)
        end)
    end)

    describe("set_most_recent", function()
        it("points _most_recent at the session without showing it", function()
            local session = create_mock_session()
            session.session_key = 1
            SessionRegistry.sessions[1] = session

            SessionRegistry.set_most_recent(1)

            assert.equal(session, SessionRegistry._most_recent)
            assert.same({}, widget_events)
        end)

        it("leaves _most_recent alone for an unknown key", function()
            local session = create_mock_session()
            session.session_key = 1
            SessionRegistry.sessions[1] = session
            SessionRegistry._most_recent = session

            SessionRegistry.set_most_recent(42)

            assert.equal(session, SessionRegistry._most_recent)
        end)
    end)

    describe("select_provider", function()
        --- @type table[]|nil
        local captured_items
        --- @type table|nil
        local captured_opts
        --- @type function|nil
        local captured_on_choice

        before_each(function()
            captured_items = nil
            captured_opts = nil
            captured_on_choice = nil

            ui_select_stub = spy.stub(vim.ui, "select")
            ui_select_stub:invokes(function(items, opts, on_choice)
                captured_items = items
                captured_opts = opts
                captured_on_choice = on_choice
            end)
        end)

        it("sorts healthy providers first then alphabetically", function()
            config_mock.provider_switcher = {
                hide_unhealthy_providers = false,
            }
            config_mock.acp_providers = {
                ["zeta-acp"] = { command = "zeta" },
                ["alpha-missing-acp"] = { command = "alpha-missing" },
                ["beta-acp"] = { command = "beta" },
                ["aardvark-missing-acp"] = {
                    command = "aardvark-missing",
                },
            }
            acp_health_mock.get_default_provider_names = function()
                return {
                    "zeta-acp",
                    "alpha-missing-acp",
                    "beta-acp",
                    "aardvark-missing-acp",
                }
            end
            acp_health_mock.is_command_available = function(cmd)
                return cmd == "zeta" or cmd == "beta"
            end

            SessionRegistry.select_provider(function() end)

            assert.is_not_nil(captured_items)
            assert.equal(4, #captured_items)
            assert.equal("beta-acp", captured_items[1].name)
            assert.is_true(captured_items[1].installed)
            assert.equal("zeta-acp", captured_items[2].name)
            assert.is_true(captured_items[2].installed)
            assert.equal("aardvark-missing-acp", captured_items[3].name)
            assert.is_false(captured_items[3].installed)
            assert.equal("alpha-missing-acp", captured_items[4].name)
            assert.is_false(captured_items[4].installed)
        end)

        it("marks provider without config as not-installed", function()
            acp_health_mock.get_default_provider_names = function()
                return { "unknown-acp" }
            end

            SessionRegistry.select_provider(function() end)

            assert.equal(1, #captured_items)
            assert.equal("unknown-acp", captured_items[1].name)
            assert.is_false(captured_items[1].installed)
        end)

        it("calls on_selected with provider name on selection", function()
            acp_health_mock.get_default_provider_names = function()
                return { "claude-acp" }
            end

            local result = nil
            SessionRegistry.select_provider(function(name)
                result = name
            end)

            captured_on_choice({ name = "claude-acp", installed = true })

            assert.equal("claude-acp", result)
        end)

        it("calls on_selected with nil on cancellation", function()
            acp_health_mock.get_default_provider_names = function()
                return { "claude-acp" }
            end

            local called = false
            local result = nil
            SessionRegistry.select_provider(function(name)
                called = true
                result = name
            end)

            captured_on_choice(nil)

            assert.is_true(called)
            assert.is_nil(result)
        end)

        describe(
            "provider selection hides unhealthy providers only when configured",
            function()
                before_each(function()
                    acp_health_mock.get_default_provider_names = function()
                        return { "claude-acp", "gemini-acp" }
                    end
                    acp_health_mock.is_command_available = function(cmd)
                        return cmd == "claude-code-acp"
                    end
                end)

                it(
                    "excludes not-installed providers when hide_unhealthy_providers is true",
                    function()
                        config_mock.provider_switcher =
                            { hide_unhealthy_providers = true }

                        SessionRegistry.select_provider(function() end)

                        assert.equal(1, #captured_items)
                        assert.equal("claude-acp", captured_items[1].name)
                        assert.is_true(captured_items[1].installed)
                    end
                )

                it(
                    "includes not-installed providers when hide_unhealthy_providers is false",
                    function()
                        config_mock.provider_switcher =
                            { hide_unhealthy_providers = false }

                        SessionRegistry.select_provider(function() end)

                        assert.equal(2, #captured_items)
                        assert.equal("claude-acp", captured_items[1].name)
                        assert.is_true(captured_items[1].installed)
                        assert.equal("gemini-acp", captured_items[2].name)
                        assert.is_false(captured_items[2].installed)
                    end
                )
            end
        )

        it(
            "passes Snacks sort override for health and fuzzy ranking",
            function()
                acp_health_mock.get_default_provider_names = function()
                    return { "claude-acp" }
                end

                SessionRegistry.select_provider(function() end)

                assert.same({
                    sort = {
                        fields = { "installed", "score:desc", "idx" },
                    },
                }, captured_opts.snacks)
            end
        )

        describe("format_item labels", function()
            before_each(function()
                acp_health_mock.get_default_provider_names = function()
                    return { "claude-acp", "gemini-acp" }
                end
                acp_health_mock.is_command_available = function(cmd)
                    return cmd == "claude-code-acp"
                end
            end)

            it(
                "appends '(current)' for the most recent session provider",
                function()
                    config_mock.provider = "claude-acp"
                    default_config_mock.provider = "gemini-acp"
                    local current = create_mock_session()
                    current.session_key = 99
                    current.provider_name = "gemini-acp"
                    SessionRegistry.sessions[99] = current
                    SessionRegistry._most_recent = current

                    SessionRegistry.select_provider(function() end)

                    local label = captured_opts.format_item({
                        name = "gemini-acp",
                        installed = true,
                    })
                    assert.equal("gemini-acp (current) ✓ available", label)
                end
            )

            it(
                "appends '(default)' for DefaultConfig.provider when not current",
                function()
                    config_mock.provider = "gemini-acp"
                    default_config_mock.provider = "claude-acp"

                    SessionRegistry.select_provider(function() end)

                    local label = captured_opts.format_item({
                        name = "claude-acp",
                        installed = true,
                    })
                    assert.equal("claude-acp (default) ✓ available", label)
                end
            )

            it("appends availability suffix based on installed flag", function()
                config_mock.provider = "none"
                default_config_mock.provider = "none"

                SessionRegistry.select_provider(function() end)

                local installed_label = captured_opts.format_item({
                    name = "claude-acp",
                    installed = true,
                })
                local missing_label = captured_opts.format_item({
                    name = "gemini-acp",
                    installed = false,
                })

                assert.equal("claude-acp ✓ available", installed_label)
                assert.equal("gemini-acp ✗ not installed", missing_label)
            end)

            it(
                "prefers '(current)' over '(default)' when both match",
                function()
                    config_mock.provider = "claude-acp"
                    default_config_mock.provider = "claude-acp"

                    SessionRegistry.select_provider(function() end)

                    local label = captured_opts.format_item({
                        name = "claude-acp",
                        installed = true,
                    })
                    assert.equal("claude-acp (current) ✓ available", label)
                end
            )
        end)
    end)
end)

describe("agentic.SessionRegistry one-shot lifecycle", function()
    local SessionRegistry = lifecycle_session_registry
    local AgentInstance = agent_instance_mock
    local SessionManager = session_manager_mock
    local get_instance_stub
    local new_stub
    local schedule_stub
    local scheduled
    local baseline_tabs
    local baseline_current_tab
    local sessions
    local events

    --- @param name string
    --- @return agentic.acp.ACPClient
    local function new_agent(name)
        local agent = { provider_config = { name = name } }
        return agent --[[@as agentic.acp.ACPClient]]
    end

    --- @return agentic.SessionManager
    local function new_session(label, visible_tab)
        local session = {
            agent = nil,
            provider_name = nil,
            widget = {
                session_key = nil,
                get_visible_tab_id = function()
                    if type(visible_tab) == "function" then
                        return visible_tab()
                    end
                    return visible_tab
                end,
                find_first_non_widget_window = function()
                    return vim.api.nvim_get_current_win()
                end,
                hide = function()
                    events[#events + 1] = label .. ":hide"
                end,
                show = function()
                    events[#events + 1] = label .. ":show"
                end,
            },
            destroy = function(self)
                self.destroyed = true
                events[#events + 1] = label .. ":destroy"
            end,
        }

        function session:prepare_start(spec)
            self.start_spec = spec
            self.key_during_start = self.session_key
            events[#events + 1] = label .. ":start"
            return {}
        end

        function session:complete_start()
            if self.destroyed then
                return
            end
            self.completed_start = true
        end

        function session:on_session_ready(on_ready, on_failure)
            self.ready_callbacks = self.ready_callbacks or {}
            self.ready_callbacks[#self.ready_callbacks + 1] = on_ready
            self.ready_callback = on_ready
            self.failure_callback = on_failure
        end

        function session:owns_ready_acp_session(session_id)
            return self.ready_owned ~= false and self.session_id == session_id
        end

        sessions[#sessions + 1] = session
        return session --[[@as agentic.SessionManager]]
    end

    before_each(function()
        for key in pairs(SessionRegistry.sessions) do
            SessionRegistry.sessions[key] = nil
        end
        SessionRegistry._next_id = 0
        SessionRegistry._most_recent = nil
        SessionRegistry._previous_most_recent = nil
        SessionRegistry._start_attempts = {}
        scheduled = {}
        baseline_current_tab = vim.api.nvim_get_current_tabpage()
        vim.t[baseline_current_tab].agentic_last_session_key = nil
        baseline_tabs = {}
        for _, tabpage in ipairs(vim.api.nvim_list_tabpages()) do
            baseline_tabs[tabpage] = true
        end
        sessions = {}
        events = {}
        schedule_stub = spy.stub(vim, "schedule")
        schedule_stub:invokes(function(callback)
            scheduled[#scheduled + 1] = callback
        end)
        get_instance_stub = spy.stub(AgentInstance, "get_instance")
        get_instance_stub:returns(new_agent("Resolved"))
        new_stub = spy.stub(SessionManager, "new")
        new_stub:invokes(function(_self, agent, provider_name)
            local session = new_session("target")
            session.agent = agent
            session.provider_name = provider_name
            return session
        end)
    end)

    after_each(function()
        for _, tabpage in ipairs(vim.api.nvim_list_tabpages()) do
            if not baseline_tabs[tabpage] then
                vim.api.nvim_set_current_tabpage(tabpage)
                vim.cmd("tabclose!")
            end
        end
        if vim.api.nvim_tabpage_is_valid(baseline_current_tab) then
            vim.t[baseline_current_tab].agentic_last_session_key = nil
            vim.api.nvim_set_current_tabpage(baseline_current_tab)
        end
        for key in pairs(SessionRegistry.sessions) do
            SessionRegistry.sessions[key] = nil
        end
        SessionRegistry._next_id = 0
        SessionRegistry._most_recent = nil
        SessionRegistry._previous_most_recent = nil
        SessionRegistry._start_attempts = {}
        schedule_stub:revert()
        new_stub:revert()
        get_instance_stub:revert()
    end)

    it("uses an injected client and publishes keys before start", function()
        local agent = new_agent("Injected")

        local target = SessionRegistry.create(
            "claude-acp",
            { kind = "load", session_id = "load-id" },
            agent
        )

        assert.is_not_nil(target)
        assert.spy(get_instance_stub).was.called(0)
        assert.equal(agent, target.agent)
        assert.equal(target.session_key, target.widget.session_key)
        assert.equal(target.session_key, target.key_during_start)
        assert.equal("load", target.start_spec.kind)
    end)

    it(
        "cancels the registry-owned start attempt before manager teardown",
        function()
            local target =
                SessionRegistry.create("claude-acp", { kind = "new" })
            local attempt = SessionRegistry._start_attempts[target]
            local complete_start_spy = spy.on(target, "complete_start")

            SessionRegistry.destroy(target.session_key)
            while #scheduled > 0 do
                table.remove(scheduled, 1)()
            end

            assert.is_true(attempt.cancelled)
            assert.spy(complete_start_spy).was.called(1)
            assert.is_nil(target.completed_start)
            assert.same({ "target:start", "target:destroy" }, events)
            complete_start_spy:revert()
        end
    )

    it("resolves before allocating and returns nil on failure", function()
        get_instance_stub:returns(nil)

        local target = SessionRegistry.create("claude-acp", { kind = "new" })

        assert.is_nil(target)
        assert.spy(new_stub).was.called(0)
        assert.equal(0, #SessionRegistry.list())
    end)

    it("uses the common guarded create path from resolve_or_create", function()
        local target = SessionRegistry.resolve_or_create()

        assert.is_not_nil(target)
        assert.equal("new", target.start_spec.kind)
        assert.spy(get_instance_stub).was.called(1)
    end)

    it("returns nil from create wrappers when resolution fails", function()
        get_instance_stub:returns(nil)
        local created_spy = spy.new(function() end)

        assert.is_nil(SessionRegistry.resolve_or_create())
        SessionRegistry.create_with_current_session_guard(function(session)
            created_spy(session)
        end)

        assert.spy(created_spy).was.called(0)
        assert.equal(0, #SessionRegistry.list())
        assert.spy(new_stub).was.called(0)
    end)

    it(
        "keeps source live until target readiness then shows before destroy",
        function()
            local current_tab = vim.api.nvim_get_current_tabpage()
            local source = new_session("source", current_tab)
            source.session_key = 40
            source.widget.session_key = 40
            SessionRegistry.sessions[40] = source
            local prepare_count = 0

            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "new" },
                {
                    agent = new_agent("Injected"),
                    prepare = function()
                        prepare_count = prepare_count + 1
                    end,
                }
            )

            assert.is_not_nil(target)
            assert.equal(source, SessionRegistry.get(40))
            assert.is_not_nil(target.ready_callback)
            target.ready_callback(target)

            assert.equal(1, prepare_count)
            assert.same({
                "target:start",
                "source:hide",
                "target:show",
                "source:destroy",
            }, events)
            assert.is_nil(SessionRegistry.get(40))
        end
    )

    it("rolls back when replacement preparation is rejected", function()
        local source = new_session("source")
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source

        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            {
                agent = new_agent("Injected"),
                prepare = function()
                    return false
                end,
            }
        )
        assert.is_not_nil(target)
        target.ready_callback(target)

        assert.equal(source, SessionRegistry.get(40))
        assert.is_nil(SessionRegistry.get(target.session_key))
        assert.same({ "target:start", "target:destroy" }, events)
    end)

    it("rolls back only the target when startup fails", function()
        local source = new_session("source")
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source

        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )
        assert.is_not_nil(target)
        target.failure_callback(target)

        assert.equal(source, SessionRegistry.get(40))
        assert.is_nil(SessionRegistry.get(target.session_key))
        assert.same({ "target:start", "target:destroy" }, events)
    end)

    it("rolls back a nil-source target when startup fails", function()
        local target = SessionRegistry.replace(
            nil,
            "claude-acp",
            { kind = "load", session_id = "load-id" },
            { agent = new_agent("Injected") }
        )

        assert.is_not_nil(target)
        target.failure_callback(target)

        assert.is_nil(SessionRegistry.get(target.session_key))
        assert.same({ "target:start", "target:destroy" }, events)
    end)

    it("skips prepare for a nil source", function()
        local prepare_count = 0
        local target = SessionRegistry.replace(
            nil,
            "claude-acp",
            { kind = "new" },
            {
                agent = new_agent("Injected"),
                prepare = function()
                    prepare_count = prepare_count + 1
                end,
            }
        )
        assert.is_not_nil(target)
        target.ready_callback(target)

        assert.equal(0, prepare_count)
        assert.same({}, target.widget.size)
        assert.same({ "target:start", "target:show" }, events)
    end)

    it("inherits size from the replaced source, not global recency", function()
        local current_tab = vim.api.nvim_get_current_tabpage()
        local source = new_session("source", current_tab)
        source.session_key = 40
        source.widget.session_key = 40
        source.widget.size = { width = 50 }
        SessionRegistry.sessions[40] = source
        local unrelated = new_session("unrelated")
        unrelated.session_key = 39
        unrelated.widget.session_key = 39
        unrelated.widget.size = { width = 70 }
        SessionRegistry.sessions[39] = unrelated
        SessionRegistry.set_most_recent(39)

        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )
        local donor
        target.widget.show = function()
            for _, session in ipairs(SessionRegistry.list()) do
                if session ~= target and session.widget.size then
                    donor = session
                    break
                end
            end
            events[#events + 1] = "target:show"
        end
        target.ready_callback(target)

        assert.equal(source, donor)
    end)

    it("destroys only the target when the source becomes stale", function()
        local source = new_session("source")
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source
        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )
        SessionRegistry.sessions[40] = nil

        target.ready_callback(target)

        assert.is_nil(SessionRegistry.get(target.session_key))
        assert.same({ "target:start", "target:destroy" }, events)
    end)

    it("leaves a live source when the target becomes stale", function()
        local source = new_session("source")
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source
        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )
        SessionRegistry.sessions[target.session_key] = nil

        target.ready_callback(target)

        assert.equal(source, SessionRegistry.get(40))
        assert.same({ "target:start" }, events)
    end)

    it("re-resolves the source tab when startup completes", function()
        local first_tab = vim.api.nvim_get_current_tabpage()
        vim.cmd("tabnew")
        local second_tab = vim.api.nvim_get_current_tabpage()
        local source_tab = first_tab
        local source = new_session("source", function()
            return source_tab
        end)
        source.widget.find_first_non_widget_window = function(_self, tabpage)
            return vim.api.nvim_tabpage_get_win(tabpage --[[@as integer]])
        end
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source
        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )
        local shown_tab
        target.widget.show = function()
            shown_tab = vim.api.nvim_get_current_tabpage()
            events[#events + 1] = "target:show"
        end

        source_tab = second_tab
        vim.api.nvim_set_current_tabpage(first_tab)
        target.ready_callback(target)

        assert.equal(second_tab, shown_tab)
    end)

    it("keeps target hidden for a hidden source", function()
        local source = new_session("source", nil)
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source
        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )

        target.ready_callback(target)

        assert.equal(target, SessionRegistry.current())
        assert.same({ "target:start", "source:destroy" }, events)
    end)

    it("rolls back a new target when placement raises", function()
        local source = new_session("source", vim.api.nvim_get_current_tabpage())
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source
        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )
        target.widget.show = function()
            error("show failed")
        end

        assert.has_no_errors(function()
            target.ready_callback(target)
        end)

        assert.equal(source, SessionRegistry.get(40))
        assert.is_nil(SessionRegistry.get(target.session_key))
        assert.equal(source, SessionRegistry.current())
        assert.same({
            "target:start",
            "source:hide",
            "target:destroy",
            "source:show",
        }, events)
    end)

    it("rolls back when a visible source has no usable anchor", function()
        local source = new_session("source", vim.api.nvim_get_current_tabpage())
        source.session_key = 40
        source.widget.session_key = 40
        source.widget.find_first_non_widget_window = function()
            return -1
        end
        SessionRegistry.sessions[40] = source
        local target = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "new" },
            { agent = new_agent("Injected") }
        )

        target.ready_callback(target)

        assert.equal(source, SessionRegistry.get(40))
        assert.is_nil(SessionRegistry.get(target.session_key))
        assert.same({ "target:start", "target:destroy" }, events)
    end)

    describe("a stacked source alone in its tab", function()
        local Config
        local ChatWidget
        local original_position
        --- @type string
        local original_splitkeep
        --- @type table<integer, boolean>
        local baseline_bufs
        --- @type integer
        local tabpage
        --- @type TestStub|nil
        local close_stub

        --- @param tab integer
        --- @return integer[]
        local function non_widget_wins(tab)
            local result = {}
            for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
                if
                    vim.api.nvim_win_get_config(winid).relative == ""
                    and not vim.w[winid].agentic_bufnr
                then
                    result[#result + 1] = winid
                end
            end
            return result
        end

        --- @param label string
        --- @return agentic.SessionManager
        local function widget_session(label)
            local session = new_session(label)
            session.widget = ChatWidget:new(function()
                return true
            end)
            local destroy = session.destroy
            function session:destroy()
                destroy(self)
                self.widget:destroy()
            end
            return session
        end

        --- @return agentic.SessionManager source
        local function visible_source()
            local source = widget_session("source")
            source.session_key = 40
            source.widget.session_key = 40
            SessionRegistry.sessions[40] = source
            source.widget:show({ focus_prompt = false })
            for _, winid in ipairs(non_widget_wins(tabpage)) do
                vim.api.nvim_win_close(winid, true)
            end
            return source
        end

        before_each(function()
            Config = require("agentic.config")
            ChatWidget = require("agentic.ui.chat_widget")
            original_position = Config.windows.position
            Config.windows.position = "stacked"
            original_splitkeep = vim.go.splitkeep
            baseline_bufs = {}
            for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
                baseline_bufs[bufnr] = true
            end
            new_stub:invokes(function(_self, agent, provider_name)
                local session = widget_session("target")
                session.agent = agent
                session.provider_name = provider_name
                return session
            end)
            vim.cmd("tabnew")
            tabpage = vim.api.nvim_get_current_tabpage()
        end)

        after_each(function()
            if close_stub then
                close_stub:revert()
                close_stub = nil
            end
            for _, session in ipairs(sessions) do
                if not session.destroyed then
                    pcall(function()
                        session.widget:destroy()
                    end)
                end
            end
            for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
                if not baseline_tabs[tab] then
                    vim.cmd(
                        "tabclose! " .. vim.api.nvim_tabpage_get_number(tab)
                    )
                end
            end
            for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
                if not baseline_bufs[bufnr] then
                    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
                end
            end
            Config.windows.position = original_position
            vim.go.splitkeep = original_splitkeep
        end)

        it("commits a replacement into the same tab", function()
            local source = visible_source()
            assert.same({}, non_widget_wins(tabpage))

            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "new" },
                { agent = new_agent("Injected") }
            )
            target.ready_callback(target)

            assert.is_nil(SessionRegistry.get(40))
            assert.is_true(source.destroyed)
            assert.equal(target, SessionRegistry.get(target.session_key))
            assert.equal(tabpage, target.widget:get_visible_tab_id())
            assert.equal(tabpage, vim.api.nvim_get_current_tabpage())
            assert.same({}, non_widget_wins(tabpage))
        end)

        it(
            "keeps a target that followed its end at the end when its fallback closes",
            function()
                vim.go.splitkeep = "screen"
                local source = visible_source()

                local target = SessionRegistry.replace(
                    source,
                    "claude-acp",
                    { kind = "new" },
                    { agent = new_agent("Injected") }
                )
                local chat = target.widget.buf_nrs.chat
                local lines = {}
                for i = 1, 300 do
                    lines[i] = "line " .. i
                end
                vim.bo[chat].modifiable = true
                vim.api.nvim_buf_set_lines(chat, 0, -1, false, lines)
                vim.api.nvim_win_call(
                    target.widget._hidden_chat_winid,
                    function()
                        vim.cmd("normal! G")
                    end
                )
                target.ready_callback(target)

                local winid = target.widget.win_nrs.chat
                assert.same({}, non_widget_wins(tabpage))
                assert.equal(300, vim.api.nvim_win_get_cursor(winid)[1])
                assert.equal(300, vim.fn.line("w$", winid))
            end
        )

        it("keeps a retained source hidden", function()
            local source = visible_source()

            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "new" },
                { agent = new_agent("Injected"), retain_source = true }
            )
            target.ready_callback(target)

            assert.equal(source, SessionRegistry.get(40))
            assert.is_nil(source.destroyed)
            assert.is_nil(source.widget:get_visible_tab_id())
            assert.equal(tabpage, target.widget:get_visible_tab_id())
            assert.same({}, non_widget_wins(tabpage))
        end)

        it("commits beside a quickfix window", function()
            local source = visible_source()
            vim.cmd("copen")
            local quickfix = vim.api.nvim_get_current_win()
            assert.equal(
                "qf",
                vim.bo[vim.api.nvim_win_get_buf(quickfix)].filetype
            )
            assert.is_nil(source.widget:find_first_non_widget_window(tabpage))

            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "new" },
                { agent = new_agent("Injected") }
            )
            target.ready_callback(target)

            assert.is_nil(SessionRegistry.get(40))
            assert.equal(tabpage, target.widget:get_visible_tab_id())
            assert.same({ quickfix }, non_widget_wins(tabpage))
        end)

        --- `WidgetLayout.close` walks `win_nrs` with `pairs`, whose order
        --- LuaJIT randomizes per process, and the window `nvim_win_call`
        --- returns to depends on that order.
        --- @param last_name string
        local function close_in_order_with_last(last_name)
            local BufHelpers = require("agentic.utils.buf_helpers")
            local WidgetLayout = require("agentic.ui.widget_layout")
            close_stub = spy.stub(WidgetLayout, "close")
            close_stub:invokes(function(win_nrs)
                local names = vim.tbl_keys(win_nrs)
                table.sort(names, function(left, right)
                    if (left == last_name) ~= (right == last_name) then
                        return right == last_name
                    end
                    return left < right
                end)
                for _, name in ipairs(names) do
                    local winid = win_nrs[name]
                    win_nrs[name] = nil
                    if BufHelpers.is_win_usable(winid) then
                        vim.api.nvim_win_close(winid, true)
                    end
                end
            end)
        end

        for _, retain_source in ipairs({ false, true }) do
            it(
                "focuses the target's input after a replacement from the source's input, retain_source "
                    .. tostring(retain_source),
                function()
                    local source = visible_source()
                    vim.api.nvim_set_current_win(source.widget.win_nrs.input)
                    close_in_order_with_last("input")

                    local target = SessionRegistry.replace(
                        source,
                        "claude-acp",
                        { kind = "new" },
                        {
                            agent = new_agent("Injected"),
                            retain_source = retain_source,
                        }
                    )
                    target.ready_callback(target)

                    local current = vim.api.nvim_get_current_win()
                    assert.equal(target.widget.win_nrs.input, current)
                    assert.equal(
                        "",
                        vim.api.nvim_win_get_config(current).relative
                    )
                    assert.equal(tabpage, vim.api.nvim_get_current_tabpage())
                end
            )
        end

        it("keeps focus in the editor window for a side layout", function()
            Config.windows.position = "right"
            local source = widget_session("source")
            source.session_key = 40
            source.widget.session_key = 40
            SessionRegistry.sessions[40] = source
            source.widget:show({ focus_prompt = false })
            local editor = non_widget_wins(tabpage)[1]
            vim.api.nvim_set_current_win(editor)

            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "new" },
                { agent = new_agent("Injected") }
            )
            target.ready_callback(target)

            assert.is_nil(SessionRegistry.get(40))
            assert.equal(tabpage, target.widget:get_visible_tab_id())
            assert.equal(editor, vim.api.nvim_get_current_win())
        end)

        it("still rolls back a side layout", function()
            Config.windows.position = "right"
            local source = visible_source()

            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "new" },
                { agent = new_agent("Injected") }
            )
            target.ready_callback(target)

            assert.equal(source, SessionRegistry.get(40))
            assert.equal(tabpage, source.widget:get_visible_tab_id())
            assert.is_nil(SessionRegistry.get(target.session_key))
            assert.same({}, non_widget_wins(tabpage))
        end)
    end)

    it("commits an already-loaded distinct target without creating", function()
        local source = new_session("source")
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source
        local target = new_session("loaded")
        target.session_id = "load-id"
        target.agent = new_agent("Injected")
        target.session_key = 41
        target.widget.session_key = 41
        SessionRegistry.sessions[41] = target

        local resolved = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "load", session_id = "load-id" },
            { agent = target.agent }
        )

        assert.equal(target, resolved)
        assert.spy(new_stub).was.called(0)
        assert.is_nil(SessionRegistry.get(40))
    end)

    it(
        "retains an already-loaded target when placement cannot commit",
        function()
            local source =
                new_session("source", vim.api.nvim_get_current_tabpage())
            source.session_key = 40
            source.widget.session_key = 40
            source.widget.find_first_non_widget_window = function()
                return -1
            end
            SessionRegistry.sessions[40] = source
            local target = new_session("loaded")
            target.session_id = "load-id"
            target.agent = new_agent("Injected")
            target.session_key = 41
            target.widget.session_key = 41
            SessionRegistry.sessions[41] = target

            local resolved = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "load", session_id = "load-id" },
                { agent = target.agent }
            )

            assert.equal(target, resolved)
            assert.equal(source, SessionRegistry.get(40))
            assert.equal(target, SessionRegistry.get(41))
            assert.same({}, events)
        end
    )

    it("retains an existing in-flight target when its wait fails", function()
        local source = new_session("source")
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source
        local target = new_session("loaded")
        target.session_id = "load-id"
        target.agent = new_agent("Injected")
        target.owns_ready_acp_session = function()
            return false
        end
        target.session_key = 41
        target.widget.session_key = 41
        SessionRegistry.sessions[41] = target

        local resolved = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "load", session_id = "load-id" },
            { agent = target.agent }
        )
        target.failure_callback(target)

        assert.equal(target, resolved)
        assert.equal(source, SessionRegistry.get(40))
        assert.equal(target, SessionRegistry.get(41))
        assert.same({}, events)
    end)

    it("treats replacement with the same loaded manager as a no-op", function()
        local source = new_session("source")
        source.session_id = "load-id"
        source.agent = new_agent("Injected")
        source.session_key = 40
        source.widget.session_key = 40
        SessionRegistry.sessions[40] = source

        local resolved = SessionRegistry.replace(
            source,
            "claude-acp",
            { kind = "load", session_id = "load-id" },
            { agent = source.agent }
        )

        assert.equal(source, resolved)
        assert.spy(new_stub).was.called(0)
        assert.same({}, events)
    end)

    it(
        "deduplicates rapid replacement requests for one in-flight target",
        function()
            local agent = new_agent("Injected")
            local source =
                new_session("source", vim.api.nvim_get_current_tabpage())
            source.session_key = 40
            source.widget.session_key = 40
            SessionRegistry.sessions[40] = source
            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "load", session_id = "load-id" },
                { agent = agent }
            )
            target.agent = agent
            target.session_id = "load-id"
            target.ready_owned = false

            local duplicate = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "load", session_id = "load-id" },
                { agent = agent }
            )
            assert.equal(target, duplicate)

            for _, callback in ipairs(target.ready_callbacks) do
                callback(target)
            end

            assert.equal(target, SessionRegistry.get(target.session_key))
            assert.is_nil(SessionRegistry.get(40))
            assert.same({
                "target:start",
                "source:hide",
                "target:show",
                "source:destroy",
            }, events)
        end
    )

    it(
        "deduplicates replacement after target readiness but before commit",
        function()
            local agent = new_agent("Injected")
            local source =
                new_session("source", vim.api.nvim_get_current_tabpage())
            source.session_key = 40
            source.widget.session_key = 40
            SessionRegistry.sessions[40] = source
            local target = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "load", session_id = "load-id" },
                { agent = agent }
            )
            target.agent = agent
            target.session_id = "load-id"

            local duplicate = SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "load", session_id = "load-id" },
                { agent = agent }
            )
            assert.equal(target, duplicate)
            assert.same({ "target:start" }, events)

            for _, callback in ipairs(target.ready_callbacks) do
                callback(target)
            end

            assert.equal(target, SessionRegistry.get(target.session_key))
            assert.is_nil(SessionRegistry.get(40))
            assert.same({
                "target:start",
                "source:hide",
                "target:show",
                "source:destroy",
            }, events)
        end
    )

    describe("reattach", function()
        local ACPClient = require("agentic.acp.acp_client")

        --- @return agentic.acp.ACPClient agent
        local function new_acp_agent()
            local agent = setmetatable({
                provider_config = { name = "Injected" },
                subscribers = {},
                sent = {},
            }, { __index = ACPClient })
            function agent:_send_notification(method, params)
                self.sent[#self.sent + 1] = { method = method, params = params }
            end
            return agent --[[@as agentic.acp.ACPClient]]
        end

        --- Subscribes on load and releases on destroy, like `SessionManager`.
        --- @param session agentic.SessionManager
        --- @param agent agentic.acp.ACPClient
        local function subscribe_like_a_manager(session, agent)
            session.agent = agent
            local prepare_start = session.prepare_start
            function session:prepare_start(spec, is_replaying)
                self.handlers = {
                    on_session_update = function() end,
                    on_request_permission = function() end,
                    on_error = function() end,
                    on_tool_call = function() end,
                    on_tool_call_update = function() end,
                }
                if spec.kind == "load" then
                    agent:_subscribe(spec.session_id, self.handlers)
                end
                return prepare_start(self, spec, is_replaying)
            end
            local destroy = session.destroy
            function session:destroy()
                if self.session_id then
                    agent:cancel_session(self.session_id, self.handlers)
                end
                destroy(self)
            end
        end

        --- @param agent agentic.acp.ACPClient
        --- @return agentic.SessionManager source
        local function loaded_source(agent)
            local source =
                new_session("source", vim.api.nvim_get_current_tabpage())
            subscribe_like_a_manager(source, agent)
            source:prepare_start(
                { kind = "load", session_id = "load-id" },
                function()
                    return true
                end
            )
            source.session_id = "load-id"
            source.session_key = 1
            source.widget.session_key = 1
            SessionRegistry.sessions[1] = source
            SessionRegistry._next_id = 1
            events = {}
            new_stub:invokes(function(_self, client, provider_name)
                local session = new_session("target")
                subscribe_like_a_manager(session, client)
                session.provider_name = provider_name
                return session
            end)
            return source
        end

        --- @param source agentic.SessionManager
        --- @param opts agentic.SessionReplacementOpts|nil
        --- @return agentic.SessionManager target
        local function reattach(source, opts)
            return SessionRegistry.replace(
                source,
                "claude-acp",
                { kind = "load", session_id = "load-id" },
                vim.tbl_extend(
                    "force",
                    { agent = source.agent, reattach = true },
                    opts or {}
                )
            )
        end

        --- @param agent agentic.acp.ACPClient
        --- @return string[] methods
        local function sent_methods(agent)
            return vim.tbl_map(function(message)
                return message.method
            end, agent.sent)
        end

        it(
            "loads the source's session into a new manager and commits it",
            function()
                local source = loaded_source(new_acp_agent())

                local target = reattach(source)

                assert.is_true(target ~= source)
                assert.same(
                    { kind = "load", session_id = "load-id" },
                    target.start_spec
                )
                target.session_id = "load-id"
                target.ready_callback(target)

                assert.same({
                    "target:start",
                    "source:hide",
                    "target:show",
                    "source:destroy",
                }, events)
                assert.is_nil(SessionRegistry.get(1))
                assert.equal(target, SessionRegistry.get(target.session_key))
            end
        )

        it(
            "keeps the target subscribed when the commit destroys the source",
            function()
                local agent = new_acp_agent()
                local source = loaded_source(agent)

                local target = reattach(source)
                assert.is_true(target ~= source)
                target.session_id = "load-id"
                target.ready_callback(target)

                assert.is_true(source.destroyed)
                assert.is_true(agent.subscribers["load-id"] == target.handlers)
                assert.same({}, sent_methods(agent))
            end
        )

        it("resolves the session id to the pending target", function()
            local agent = new_acp_agent()
            local source = loaded_source(agent)

            local target = reattach(source)

            assert.is_true(target ~= source)
            assert.is_true(target.session_key > source.session_key)
            assert.equal(
                target,
                SessionRegistry.find_by_acp_session_id("load-id", agent)
            )
        end)

        it(
            "hands the session back to the source when the commit rolls back",
            function()
                local agent = new_acp_agent()
                local source = loaded_source(agent)

                local target = reattach(source, {
                    prepare = function()
                        return false
                    end,
                })
                assert.is_true(target ~= source)
                target.session_id = "load-id"
                target.ready_callback(target)

                assert.is_true(target.destroyed)
                assert.equal(source, SessionRegistry.get(1))
                assert.is_true(agent.subscribers["load-id"] == source.handlers)
                assert.same({}, sent_methods(agent))
            end
        )

        it(
            "releases the target once when the source is destroyed during a pending reattach",
            function()
                local agent = new_acp_agent()
                local source = loaded_source(agent)

                local target = reattach(source)
                assert.is_true(target ~= source)
                local target_owned_before = agent.subscribers["load-id"]
                    == target.handlers
                SessionRegistry.destroy(1)
                local sent_after_source_destroy = sent_methods(agent)
                target.session_id = "load-id"
                target.ready_callback(target)

                assert.is_true(target_owned_before)
                assert.is_true(source.destroyed)
                assert.same({}, sent_after_source_destroy)
                assert.is_true(target.destroyed)
                assert.is_nil(SessionRegistry.get(target.session_key))
                assert.same({ "session/cancel" }, sent_methods(agent))
                assert.equal(agent.sent[1].params.sessionId, "load-id")
                assert.is_nil(agent.subscribers["load-id"])
            end
        )
    end)
end)
