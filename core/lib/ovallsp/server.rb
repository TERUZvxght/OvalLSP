# frozen_string_literal: true

require "set"
require "digest"
require_relative "io/framed_reader"
require_relative "io/framed_writer"
require_relative "document_store"
require_relative "parser_service"
require_relative "workspace_index"
require_relative "uri_util"
require_relative "local_inferencer"
require_relative "index/document_symbol_builder"
require_relative "routes/route_registry"
require_relative "routes/controller_naming"
require_relative "erb/ruby_region_extractor"
require_relative "rails_bootstrap"
require_relative "background_tasks"
require_relative "cold_indexer"
require_relative "semantic/hierarchy_index"
require_relative "semantic/method_resolver"
require_relative "semantic/method_summary_store"
require_relative "semantic/method_analyzer"
require_relative "semantic/query_context"
require_relative "semantic/query_service"
require_relative "semantic/reference_index"
require_relative "semantic/reference_resolver"
require_relative "diagnostics/engine"
require_relative "code_actions/closest"
require_relative "code_actions/method_definition"
require_relative "code_actions/missing_require"
require_relative "code_actions/require_insertion"
require_relative "rename/planner"
require_relative "rename/files"
require_relative "signatures/environment"

module Ovallsp
  # LSP transport + request router. Task 001 scope: initialize/initialized,
  # didOpen/didChange/didClose, a fixed hover response, and shutdown/exit.
  # Task 002 adds per-document FileSummary extraction (Prism) and
  # textDocument/documentSymbol. Task 003 adds a workspace-wide index behind
  # textDocument/definition (lexical, name-based — see WorkspaceIndex),
  # workspace/symbol, and workspace/didChangeWatchedFiles. Task 004 adds the
  # custom ovallsp/explainType request, backed by LocalInferencer. Task 006
  # adds route-helper completion/signatureHelp/definition, backed by a
  # Routes::RouteRegistry either injected directly (tests) or populated by
  # RailsBootstrap once the client confirms the workspace is trusted (see
  # #maybe_start_agent — docs/02-architecture.md section 11: untrusted
  # workspaces get static analysis only, never Agent/Bundler code
  # execution). Task 008 makes ovallsp/explainType propagate a conventional
  # controller action's instance variables into its .erb view.
  class Server
    JSONRPC_VERSION = "2.0"

    METHOD_NOT_FOUND = -32601
    INTERNAL_ERROR = -32603
    REQUEST_FAILED = -32803

    # A request that is understood and not carried out, for the reason its
    # message gives the user.
    RequestRefused = Class.new(StandardError)

    FILE_CHANGE_DELETED = 3

    def initialize(input:, output:, logger:, route_registry: Routes::RouteRegistry.new,
                   model_registry: Models::ModelRegistry.new, workspace_root: Dir.pwd,
                   ancestry_registry: Runtime::AncestryRegistry.new,
                   agent_bootstrap: RailsBootstrap, background_task_shutdown_timeout: BackgroundTasks::DEFAULT_SHUTDOWN_TIMEOUT)
      @reader = Ovallsp::IO::FramedReader.new(input)
      @writer = Ovallsp::IO::FramedWriter.new(output)
      @logger = logger
      @workspace_root = workspace_root
      @document_store = DocumentStore.new
      @parser_service = ParserService.new
      # **Assembled, not wired here** (`042`'s D8). Every collaborator
      # below reads the others, and building that graph in a second place
      # is running a second program -- which is how `024.103` and
      # `024.112` were each measured against a harness that could not see
      # the fix. `core/spec/meta/analysis_stack_spec.rb` fails if anything
      # outside `AnalysisStack` constructs one of them.
      @signatures = load_signatures_environment
      @analysis = AnalysisStack.build(signatures: @signatures, model_registry: model_registry)
      @workspace_index = @analysis.workspace_index
      @hierarchy_index = @analysis.hierarchy_index
      @method_resolver = @analysis.method_resolver
      @method_summary_store = @analysis.method_summary_store
      @generated_method_index = @analysis.generated_method_index
      @observation_store = @analysis.observation_store
      @method_analyzer = @analysis.method_analyzer
      @local_inferencer = @analysis.local_inferencer
      @helper_ivars = {}
      @workspace_pass_mutex = Mutex.new
      @workspace_pass_running = false
      @workspace_pass_requested = false
      @route_registry = route_registry
      @model_registry = model_registry
      @ancestry_registry = ancestry_registry
      @agent_bootstrap = agent_bootstrap
      @agent_manager = nil
      @gem_index = Semantic::GemIndex.empty
      @agent_restart_mutex = Mutex.new
      @agent_refresh_mutex = Mutex.new
      # Serializing agent refreshes fixed out-of-order writes but made
      # every refresh queue behind the previous one, so a wedged Agent
      # (each round trip burning its full timeout) accumulated blocked
      # threads without bound -- a rebase or a long migration can fire
      # didChangeWatchedFiles repeatedly, and every one of those queued
      # refreshes is already stale by the time it runs.
      #
      # Whole-section refreshes are superseded by generation: only the
      # newest queued routes/all-models refresh does the work. Targeted
      # model refreshes cannot be dropped that way -- a later refresh of
      # ["Team"] says nothing about an earlier ["User"] -- so their names
      # are coalesced into one pending set instead, and whichever thread
      # wins the mutex drains and refreshes the whole set at once.
      @refresh_state_mutex = Mutex.new
      @refresh_generations = Hash.new(0)
      @pending_model_names = []
      @model_refresh_waiter = nil
      @ancestry_question_worker = nil
      @file_summaries = {}
      @index_mutation_mutex = Mutex.new
      @gem_signature_paths = []
      @library = Library::Session.new(analysis: @analysis, mutex: @index_mutation_mutex, logger: @logger,
                                      cache_root: cache_root)
      @shutdown_received = false
      @query_service = Semantic::QueryService.new(
        local_inferencer: @local_inferencer, method_resolver: @method_resolver, model_registry: @model_registry,
        signatures: @signatures, workspace_index: @workspace_index,
        guessing_inferencer: @analysis.guessing_inferencer
      )
      @workspace_diagnostics = WorkspaceDiagnostics.new(
        analyze: method(:workspace_findings_for),
        # The pass carries the analysis payload unchanged, including the
        # configuration of an empty answer. Unpack it only at publication.
        publish: ->(uri, (findings, configuration), **options) {
          publish_findings(uri, findings, configuration: configuration, **options)
        },
        # Read before each file is opened, so a result is dated by what
        # was known when its content was read (`024.345`).
        generation: -> { @workspace_index.generation },
        open_in_buffer: ->(uri) { !@document_store.fetch(uri: uri).nil? },
        logger: @logger
      )
      @constant_names = Features::ConstantNames.new(workspace_index: @workspace_index, hierarchy_index: @hierarchy_index,
                                                    signatures: @signatures)
      @prefix_completion = Semantic::PrefixCompletion.new(
        query_service: @query_service, workspace_index: @workspace_index, constant_names: @constant_names
      )
      @reference_index = Semantic::ReferenceIndex.new(on_demand: method(:find_references_named))
      @reference_state_mutex = Mutex.new
      @reference_rebuild_mutex = Mutex.new
      @reference_dirty_token = 0
      @references_found_in = nil
      @reference_names_found = Set.new
      @reference_resolver = Semantic::ReferenceResolver.new(
        workspace_index: @workspace_index, method_resolver: @method_resolver, local_inferencer: @local_inferencer,
        model_registry: @model_registry, route_registry: @route_registry, signatures: @signatures,
        given: method(:view_initial_env), view_owner: ->(uri) { controller_ivars.owner_of(uri) }
      )
      @diagnostics_engine = Diagnostics::Engine.new
      @diagnostics_configuration = Diagnostics::Configuration.new
      @rename_planner = Rename::Planner.new(workspace_index: @workspace_index, reference_index: @reference_index,
                                            hierarchy_index: @hierarchy_index)
      @observation_runner = Observation::Runner.new(logger: @logger)
      @observation_test_command = nil
      @cold_indexing = false
      # Per-uri memory of the last version published, and the mutex that
      # orders every writer against it. See #publish_findings.
      @last_published_version = {}
      # The disk half's memory (`024.342`); see `#publish_findings`.
      @last_disk_generation = {}
      @publish_state_mutex = Mutex.new
      # Which uris have changed and not yet been analysed. A set, because
      # ten edits to one file are one thing to analyse -- 037's C9. Its
      # mutex guards nothing else and is taken inside nothing else.
      @pending_analysis = Set.new
      @settled_analysis_mutex = Mutex.new
      @agent_supervisor = AgentSupervisor.new
      @agent_retry_mutex = Mutex.new
      @agent_retry_generation = 0
      @background_tasks = BackgroundTasks.new(shutdown_timeout: background_task_shutdown_timeout)
    end

    # Runs the read/dispatch loop until `exit` is received or the input
    # stream closes. Returns the process exit code the LSP spec expects:
    # 0 if `shutdown` preceded `exit`, 1 otherwise.
    #
    # `ensure shutdown_background_tasks` runs on every exit path -- EOF
    # (client disconnected without a clean shutdown/exit), a normal
    # `exit`, or an exception escaping the loop -- so a Runtime Agent
    # bootstrap thread (or any other background thread Server owns) never
    # outlives #run itself. Found necessary by a leaked bootstrap thread
    # surviving past the end of the RSpec example that started it and
    # touching that example's already-torn-down RSpec doubles from inside
    # a *later* example (spec/ovallsp/server_workspace_trust_spec.rb).
    def run
      loop do
        message = begin
          @reader.read_message
        rescue Ovallsp::IO::FramedReader::EOF
          break
        rescue Ovallsp::IO::FramedReader::ProtocolError => e
          # A malformed frame carries no id, so there is nobody to answer
          # -- but it is also not a reason to end the session. Until
          # 0.2.6 every one of these (`Content-Length: -5`, a missing
          # header, a body that is not JSON) escaped `run` and the
          # process exited 1 with a raw backtrace, leaving the client's
          # next request unanswered. Only a client can send one, but a
          # reconnect or one stray byte on stdin was enough.
          @logger.error("skipping a malformed message: #{e.message}")
          # Drained here too. A malformed frame queued behind a
          # `didChange` meant `input_ready?` was true when that change was
          # dispatched, so nothing drained there either -- and `next`
          # returns to a blocking read. The pending analysis was then lost
          # for the rest of the session, leaving the panel describing text
          # the developer had already replaced. 0.2.6's own note on this
          # rescue is that "a reconnect or one stray byte on stdin was
          # enough" to reach it.
          drain_settled_analyses
          next
        end

        result = dispatch(message)
        # **Analysis follows the settled state, not every event** (037's
        # C9). A `didChange` records that its uri needs analysing; the
        # analysis itself runs only once nothing else is waiting to be
        # read, so a burst of keystrokes produces one analysis of where
        # the buffer landed rather than one per edit.
        #
        # It is not a debounce: there is no interval to tune and no
        # waiter thread. The question asked is "is there more input", and
        # a reader that cannot answer it says no -- which analyses
        # immediately, as every release before this one did.
        #
        # The last edit of a session is the one whose answer the developer
        # is looking at, and it is the call *after* the loop that
        # guarantees it -- `break` runs straight into it, with no rescue
        # or ensure between. A second drain before the break was written
        # here too, with a comment claiming it mattered; nothing could
        # fail on removing it.
        drain_settled_analyses unless @reader.input_ready?
        break if result == :exit
      end

      drain_settled_analyses
      @shutdown_received ? 0 : 1
    ensure
      shutdown_background_tasks
    end

    private

    # Idempotent (BackgroundTasks#shutdown itself no-ops on a second
    # call), bounded (never an unlimited #join -- see BackgroundTasks),
    # and must never raise out of #run's `ensure` -- a cleanup failure is
    # logged and swallowed, not left to crash the whole process on its way
    # out.
    def shutdown_background_tasks
      # Asked to stop *before* the bounded join, not left for it: a
      # workspace pass checks its token between files, so closing it first
      # lets it finish the file it is on and return. #close rather than
      # #begin_pass: a pass is started from inside another background
      # thread, which could otherwise begin a fresh, valid one after this
      # point and be killed by the join instead of returning (0.2.0).
      @workspace_diagnostics&.close
      @background_tasks.shutdown
    rescue StandardError => e
      begin
        @logger.error("error during background task shutdown: #{e.class}: #{e.message}")
      rescue StandardError
        nil
      end
    end

    # The one place `bootstrap.start`'s return value is trusted: contract
    # is "an object responding to #ready?/#stop, or nil"
    # (docs/design/tasks/022-compatibility-resilience-and-release.md).
    # A test double, or a future bootstrap implementation, that returns
    # something else (a Symbol, an Integer -- `sleep`'s own return value
    # bit a real bug in this codebase's own spec fixtures once) must not
    # crash whatever thread happens to call `#ready?` on it next; it
    # degrades to static-only instead, the same outcome as a genuine
    # bootstrap failure. This check is a boundary safety net, not a
    # substitute for the thread-lifecycle fix above -- it doesn't change
    # when or whether a bootstrap thread gets reclaimed, only what happens
    # to whatever value it happened to produce.
    def coerce_agent_manager(candidate)
      return nil if candidate.nil?
      return candidate if candidate.respond_to?(:stop)

      @logger.error(
        "Runtime Agent bootstrap returned a #{candidate.class} instead of nil or an object responding to " \
        "#stop; treating this as a contract violation and falling back to static-only mode"
      )
      nil
    end

    # A plain `manager&.ready?` isn't safe here: #coerce_agent_manager's
    # minimal contract check only requires #stop, and several existing
    # test doubles across this codebase intentionally model a manager that
    # implements #stop but not #ready? -- and the underlying reported bug
    # was exactly a NoMethodError from calling #ready? on a value that
    # didn't have it (there, an Integer that failed #coerce_agent_manager's
    # check too, but the same guard belongs here as well since a
    # #stop-only manager legitimately passes that check).
    def agent_manager_ready?(manager)
      manager.respond_to?(:ready?) && manager.ready?
    end

    # The editor's `rootUri` is the workspace root, not whatever this
    # process's cwd resolves to.
    #
    # Core never read `rootUri` at all and defaulted to `Dir.pwd`. The
    # extension spawns it with `cwd: folder.uri.fsPath`, and a child
    # started with its cwd on a symlink reports the **resolved** path --
    # so the workspace pass built every uri under the real path while
    # every editor-driven message used the symlink path. The same file
    # then appeared twice in the Problems panel, and the resolved-path
    # copy could never be cleared, because nothing publishes to that uri
    # again (`024.98`). A symlinked checkout is ordinary: `/tmp` on
    # macOS, git worktrees, `~/src` pointing at a volume.
    #
    # `rootUri` wins because it is what the user sees and what every
    # editor-driven message carries. A client that sends none keeps this
    # process's cwd, which is what a direct stdio session and every
    # existing caller rely on.
    #
    # Nothing has been *indexed* under the old root when this runs --
    # `initialize` is the first message. The signature environment is the
    # exception: it is built in the constructor, from the cwd, before any
    # message arrives. For the symlink case both roots name the same
    # files, but a client that spawns from the editor's own directory
    # (nvim's lspconfig, Emacs' lsp-mode) would otherwise index one tree
    # and read `sig/` from another. So it is rebuilt when the root
    # actually moves, and only then.
    #
    # `workspaceFolders` is read as well: a client may send it with
    # `rootUri: null`, and `rootUri` is deprecated in the specification.
    # The first folder is the root, which is what a single-folder session
    # means; multi-root remains one Core process per folder
    # (`vscode/src/extension.ts`), so there is nothing here to choose
    # between.
    def adopt_client_workspace_root(params)
      path = client_workspace_root(params)
      return if path.nil? || path == @workspace_root

      @logger.info("workspace root from the client: #{path}")
      @workspace_root = path
      # **Reloaded in place, not replaced.** `AnalysisStack` was handed
      # this object at construction, so assigning a new one here left
      # the stack -- the local inferencer, and the hierarchy index that
      # reads signatures to decide whether a bare name already denotes
      # something -- holding one loaded from the process's own cwd,
      # while every request-time reader got the adopted one. Two
      # environments in one server, and which answered depended on
      # which collaborator was asked. The reload path below already
      # calls `#load` on the environment in place for exactly this
      # reason; this is the same call at the other site.
      reload_signatures
    end

    def client_workspace_root(params)
      return nil unless params.is_a?(Hash)

      candidate = params[:rootUri]
      candidate = Array(params[:workspaceFolders]).first&.dig(:uri) if candidate.nil? || candidate.to_s.empty?
      return nil if candidate.nil? || candidate.to_s.empty?

      path = UriUtil.to_path(candidate.to_s)
      path if path && File.directory?(path)
    end

    def dispatch(message)
      method = message[:method]
      id = message[:id]

      case method
      when "initialize"
        adopt_client_workspace_root(message[:params])
        @markdown_hover = Array(message.dig(:params, :capabilities, :textDocument, :hover, :contentFormat)).include?("markdown")
        @markdown_documentation = Array(message.dig(:params, :capabilities, :textDocument, :completion, :completionItem,
                                                    :documentationFormat)).include?("markdown")
        @versioned_document_edits = message.dig(:params, :capabilities, :workspace, :workspaceEdit, :documentChanges) == true
        @moves_files = @versioned_document_edits &&
                       Array(message.dig(:params, :capabilities, :workspace, :workspaceEdit, :resourceOperations)).include?("rename")
        @publish_state_mutex.synchronize do
          @diagnostics_configuration = diagnostics_configuration_from(message[:params])
        end
        @observation_test_command = observation_test_command_from(message[:params])
        @library.gem_homes = gem_homes_from(message[:params])
        # Kept, not merely consulted. Until 0.2.5 trust was read out of
        # these params at `maybe_start_agent` and nowhere else, so every
        # other request that reaches code execution had to be trusted to
        # not need it -- which is a property of the callers, not of the
        # server. `initialize` is the only message that carries it, so
        # this is the only place it can be recorded.
        @workspace_trusted = workspace_trusted?(message[:params])
        respond(id, initialize_result)
        start_cold_index
        start_library_index
        maybe_start_agent
      when "initialized"
        # no-op: nothing to do yet at this task's scope.
      when "shutdown"
        @shutdown_received = true
        respond(id, nil)
      when "exit"
        return :exit
      when "textDocument/didOpen"
        handle_did_open(message[:params])
      when "textDocument/didChange"
        handle_did_change(message[:params])
      when "textDocument/didClose"
        handle_did_close(message[:params])
      when "textDocument/hover"
        respond(id, with_index_snapshot { hover_result(message[:params]) })
      when "textDocument/documentSymbol"
        respond(id, with_index_snapshot { document_symbol_result(message[:params]) })
      when "textDocument/definition"
        respond(id, with_index_snapshot { definition_result(message[:params]) })
      when "workspace/symbol"
        # 024.137: WorkspaceIndex#search synchronises on its own internal
        # @mutex, so this workspace-only request need not wait for a
        # background pass holding @index_mutation_mutex. Search still
        # contends with index writers on the inner mutex, and foreground
        # analysis still occupies this same dispatch thread.
        respond(id, workspace_symbol_result(message[:params]))
      when "workspace/didChangeWatchedFiles"
        handle_did_change_watched_files(message[:params])
      when "workspace/didChangeConfiguration"
        update_configuration(message[:params])
      when "ovallsp/explainType"
        respond(id, with_index_snapshot { explain_type_result(message[:params]) })
      when "textDocument/completion"
        respond(id, with_index_snapshot { completion_result(message[:params]) })
      when "textDocument/semanticTokens/full"
        respond(id, semantic_tokens_result(message[:params]))
      when "completionItem/resolve"
        respond(id, with_index_snapshot { completion_resolve_result(message[:params]) })
      when "textDocument/signatureHelp"
        respond(id, with_index_snapshot { signature_help_result(message[:params]) })
      when "textDocument/references"
        respond(id, with_index_snapshot { references_result(message[:params]) })
      when "textDocument/documentHighlight"
        respond(id, with_index_snapshot { document_highlight_result(message[:params]) })
      when "textDocument/codeAction"
        respond(id, with_index_snapshot { code_action_result(message[:params]) })
      when "textDocument/inlayHint"
        respond(id, with_index_snapshot { inlay_hint_result(message[:params]) })
      when "textDocument/typeDefinition"
        respond(id, with_index_snapshot { type_definition_result(message[:params]) })
      when "textDocument/onTypeFormatting"
        respond(id, on_type_formatting_result(message[:params]))
      when "textDocument/implementation"
        respond(id, with_index_snapshot { implementation_result(message[:params]) })
      when "textDocument/prepareTypeHierarchy"
        respond(id, with_index_snapshot { prepare_type_hierarchy_result(message[:params]) })
      when "typeHierarchy/supertypes"
        respond(id, with_index_snapshot { type_hierarchy.supertypes(message.dig(:params, :item, :data, :name)) })
      when "typeHierarchy/subtypes"
        respond(id, with_index_snapshot { type_hierarchy.subtypes(message.dig(:params, :item, :data, :name)) })
      when "textDocument/foldingRange"
        respond(id, folding_range_result(message[:params]))
      when "textDocument/selectionRange"
        respond(id, selection_range_result(message[:params]))
      when "textDocument/prepareCallHierarchy"
        respond(id, with_index_snapshot { prepare_call_hierarchy_result(message[:params]) })
      when "callHierarchy/incomingCalls"
        respond(id, with_index_snapshot { incoming_calls_result(message[:params]) })
      when "callHierarchy/outgoingCalls"
        respond(id, with_index_snapshot { outgoing_calls_result(message[:params]) })
      when "textDocument/prepareRename"
        respond(id, with_index_snapshot { prepare_rename_result(message[:params]) })
      when "textDocument/rename"
        respond(id, with_index_snapshot { rename_result(message[:params]) })
      when "ovallsp/runObservedTests"
        respond(id, run_observed_tests_result(message[:params]))
      when "ovallsp/clearObservedTypes"
        respond(id, clear_observed_types_result(message[:params]))
      when "ovallsp/showTypeEvidence"
        respond(id, with_index_snapshot { show_type_evidence_result(message[:params]) })
      when "ovallsp/status"
        respond(id, status_result(message[:params]))
      when "ovallsp/restartAgent"
        respond(id, restart_agent_result(message[:params]))
      when "ovallsp/reindexWorkspace"
        respond(id, reindex_workspace_result(message[:params]))
      else
        handle_unknown_method(method, id)
      end

      nil
    rescue RequestRefused => e
      @logger.warn("#{method} refused: #{e.message}")
      respond_error(id, code: REQUEST_FAILED, message: e.message) if id
      nil
    rescue *FAILURES => e
      handle_dispatch_error(method, id, e)
      nil
    end

    def with_index_snapshot(&block)
      @index_mutation_mutex.synchronize(&block)
    end

    def handle_unknown_method(method, id)
      if id
        respond_error(id, code: METHOD_NOT_FOUND, message: "Method not found: #{method}")
      else
        @logger.warn("ignoring unknown notification: #{method}")
      end
    end

    def handle_dispatch_error(method, id, error)
      @logger.error("error handling #{method.inspect}: #{error.class}: #{error.message}")
      respond_error(id, code: INTERNAL_ERROR, message: "internal error") if id
    end

    def handle_did_open(params)
      doc = params.fetch(:textDocument)
      document = @document_store.open(
        uri: doc.fetch(:uri),
        text: doc.fetch(:text),
        version: doc.fetch(:version),
        language_id: doc.fetch(:languageId)
      )
      reindex(document)
    end

    def handle_did_change(params)
      doc = params.fetch(:textDocument)
      document = @document_store.change(
        uri: doc.fetch(:uri),
        version: doc.fetch(:version),
        changes: params.fetch(:contentChanges)
      )
      reindex(document)
    end

    # Closing a buffer ends its authority over WorkspaceIndex — whatever's
    # on disk becomes the truth again (docs/design/tasks/008.5-runtime-and-index-corrections.md).
    # Without this, closing an unsaved new file (or unsaved edits to an
    # existing one) left its buffer-only declarations in WorkspaceIndex
    # forever, showing up in completion/definition/workspace symbol
    # results for a file nobody has open anymore and whose disk content
    # (if any) says something else entirely.
    def handle_did_close(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      @document_store.close(uri: uri)
      # `@file_summaries.delete(uri)` used to run here too, outside the
      # index lock -- redundant, since #remove_index_contribution deletes
      # the same key one line below *inside* it, and a lock-discipline
      # exception the rest of this file no longer makes.

      # Unconditional and first: WorkspaceIndex#replace_file now refuses to
      # let any disk-sourced summary overwrite a buffer-sourced one for the
      # same uri (the whole point of Task 008.6's open-buffer-always-wins
      # guarantee) — closing the buffer is the one legitimate transition
      # away from that protection, and it must happen *before*
      # #reindex_from_disk's own replace_file call, or that call would see
      # a still-buffer-sourced existing entry and be silently rejected as
      # stale (docs/design/tasks/008.6-agent-and-index-hardening.md).
      from_a_gem = @library.include?(uri)
      @index_mutation_mutex.synchronize do
        remove_index_contribution(uri)
        @library.restore(uri)
      end
      clear_findings(uri)
      return if from_a_gem

      path = UriUtil.to_path(uri)
      publish_workspace_diagnostics_later(uri) if path && File.file?(path) && reindex_from_disk(uri)
    end

    def reindex(document)
      summary = @parser_service.summarize(UnfinishedLine.finish(document))
      if apply_file_summary(summary)
        invalidate_stale_observations
        note_analysis_needed(document.uri)
      end
    rescue StandardError => e
      # Parsing must never take the server down: keep the previous summary
      # (if any) and let static features degrade gracefully for this file.
      @logger.error("failed to summarize #{document.uri}: #{e.class}: #{e.message}")
    end

    # Task 015: computed and published synchronously, in the same dispatch
    # turn that already owns `document`'s current version.
    #
    # **That is no longer how it runs.** Since 0.2.10 a `didChange`
    # records the uri and `#drain_settled_analyses` performs the analysis
    # once nothing else is waiting to be read, re-reading the store when
    # it does (037's C9). What replaced the by-construction argument is
    # the funnel: `#publish_findings` takes the document the findings were
    # computed from and compares its `buffer_id`, so an answer cannot be
    # attributed to a buffer it was not computed from however long the
    # gap is.
    #
    # This is the *buffer* path. Until 0.2.0 it was the only one, on the
    # reasoning that an unopened file has no client-side buffer to attach
    # a notification to -- which `WorkspaceDiagnostics`' own header
    # rejects, because LSP does not work that way: a client shows a
    # `publishDiagnostics` for any uri. `#reindex_from_disk` now publishes
    # too, through the workspace pass rather than here, so that the two
    # cannot both claim the last word on one uri.
    # The uri whose buffer has changed, remembered rather than analysed on
    # the spot. `#drain_settled_analyses` reads the *store* when it runs,
    # so what gets analysed is wherever the buffer has arrived by then --
    # which is why the pending record is a set of uris and not a set of
    # documents.
    def note_analysis_needed(uri)
      @settled_analysis_mutex.synchronize { @pending_analysis << uri }
    end

    def drain_settled_analyses
      index_required_gems
      pending = @settled_analysis_mutex.synchronize do
        taken = @pending_analysis.to_a
        @pending_analysis.clear
        taken
      end

      until pending.empty?
        document = @document_store.fetch(uri: pending.first)
        break if document && !analysed_undisturbed?(document)

        @getting_ready = pending.shift
      end
      pending.each { |uri| note_analysis_needed(uri) }
      get_ready if pending.empty? && @getting_ready
    end

    # What was edited last is what is asked about next.
    def get_ready
      uri = @getting_ready
      @getting_ready = nil
      document = analyzable_document(@document_store.fetch(uri: uri))
      giving_way { with_index_snapshot { @query_service.get_ready(document) } } if document
    rescue Interrupted
      @getting_ready = uri
    rescue *FAILURES => e
      @logger.error("failed to get ready for #{uri}: #{e.class}: #{e.message}")
    end

    def giving_way(&) = Interruption.when(-> { @reader.input_ready? }, &)

    # The diagnostics of a buffer are nobody's question, and may take
    # seconds where many methods lean on each other: whoever does ask is
    # answered first, and they are begun again -- unless nobody has left time
    # for any this long, in seconds.
    LONGEST_WAIT = 10

    def analysed_undisturbed?(document)
      if @put_off_since && seconds - @put_off_since >= LONGEST_WAIT
        publish_diagnostics(document)
      else
        giving_way { publish_diagnostics(document) }
      end
      @put_off_since = nil
      true
    rescue Interrupted
      @put_off_since ||= seconds
      @local_inferencer.forget
      false
    end

    def seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def publish_diagnostics(document)
      return if @library.include?(document.uri)

      # Whether there is a running application to ask has to be known
      # *before* the check runs, not after: a receiver it cannot judge
      # statically is one it must defer on rather than guess about, and
      # deferring is only right when an answer can actually arrive.
      @ancestry_registry.activate! if agent_manager_ready?(@agent_manager)
      ensure_gem_index
      configuration = @publish_state_mutex.synchronize { @diagnostics_configuration }
      findings = with_index_snapshot do
        context = diagnostics_semantic_context.with(assigned_ivars: assigned_ivars_for(document.uri, document), given: certainly_given(document.uri))
        @diagnostics_engine.analyze(document: document, semantic_context: context, configuration: configuration)
      end
      # A call the caret is still inside is not a call the user wrote --
      # `Diagnostics::MidEditCall`, `024.41`. Filtered here rather than in
      # the engine because the caret is a fact about the *buffer*, which
      # the engine is deliberately not given: it analyses text, and the
      # same text opened from disk must still say what Ruby says.
      publish_findings(document.uri, Diagnostics::MidEditCall.filter(findings, document),
                       document: document, configuration: configuration)
    rescue *FAILURES => e
      @logger.error("failed to compute diagnostics for #{document.uri}: #{e.class}: #{e.message}")
    ensure
      # Outside the rescue above, which is about computing *this*
      # document's diagnostics: a failure to dispatch the Agent question
      # reported as "failed to compute diagnostics for <uri>" would send
      # anyone reading the log to entirely the wrong place.
      begin
        answer_pending_ancestry_questions
      rescue StandardError => e
        @logger.error("failed to ask the Runtime Agent about pending ancestries: #{e.class}: #{e.message}")
      end
    end

    # The one funnel every publish goes through, and since 0.2.7 the one
    # place that remembers what was last sent for a uri.
    #
    # Four kinds of writer reach here: the dispatch thread, the workspace
    # pass on its own thread, the background republish sites, and the
    # changed-files batch thread. Nothing ordered them, and `024.56`
    # records the reproduced sequence for a closed file -- findings, the
    # clear, the findings again -- present in every shipped build. The
    # same gap the other way round puts stale findings back over newer
    # ones.
    #
    # Four rules, all per-uri and all decided *and written* under one
    # mutex. The lock spans the write on purpose: holding it only over the
    # decision orders admission rather than arrival, so an admitted older
    # publish could still reach the client after a newer one -- observed
    # by parking a thread between the two. It costs nothing, because
    # `FramedWriter` serialises every frame anyway.
    #
    # - **A versioned publish is a buffer's answer**, so that buffer must
    #   still be open. This is `024.56`'s sequence: findings, the clear on
    #   `didClose`, then a background pass already in flight arriving with
    #   the findings again. The version rule alone cannot stop it, because
    #   the clear resets the memory.
    # - **And it must be the same buffer.** The first version of this
    #   funnel checked only that *something* was open, and that introduced
    #   a worse defect than the one it fixed: close a tab mid-republish
    #   and reopen it, the editor hands out a fresh document at version 1,
    #   the stale publish at version 47 finds an open buffer and an empty
    #   memory, and every edit afterwards is refused as older. The panel
    #   then shows the pre-close errors on text already fixed, for as many
    #   edits as the old buffer had accumulated. A buffer never publishes
    #   ahead of itself -- the document came out of the store -- so a
    #   version above what the store holds now belongs to a closed one.
    # - **An older version is dropped**; the *same* version is let
    #   through, because a later pass legitimately knows more about it
    #   (the Agent answering, routes arriving) and refusing it would
    #   switch those off.
    # - **A clear always wins and resets**, because closing a file is not
    #   something a stale computation may overrule.
    #
    # A versionless publish is the workspace pass, which analyses files
    # nobody has open. It is not ordered against a buffer's numbers -- but
    # it is refused for a uri that *is* open, which is the property
    # `WorkspaceDiagnostics` already believes it holds and enforces with a
    # two-statement check a `didOpen` can land inside. The funnel holds
    # the uri, so it can make that true rather than likely.
    #
    # The memory lives here rather than in `FramedWriter`, which also
    # carries responses and must stay a dumb frame mutex. 029's M-3, and
    # it rests on M-2: ordering by a version number is only meaningful
    # once text and version cannot be read torn.
    # Answers whether the publish reached the client, because a caller can
    # need to know: `WorkspaceDiagnostics` counts analysed files by it,
    # and that count bounds the pass and drives its truncation log. It
    # returned `true` unconditionally and so counted files nothing was
    # published for.
    # Takes the *document the findings were computed from*, not a version
    # integer re-derived at the end. A version is chosen by the client and
    # is only meaningful within one buffer; carrying the buffer makes the
    # comparison well-defined, and makes a close-and-reopen refusable in
    # both directions rather than only when the client happens to number
    # downwards (037's C3, and `024.56`'s other half).
    #
    # A document with a nil version is a disk read -- the workspace pass
    # -- and may only speak for a uri nobody has open, exactly as before.
    # `generation:` is the disk half's ordering, and it is a parameter
    # rather than something read off the findings because **the empty list
    # is the answer that most needs ordering**: "this file is clean now"
    # carries no `Finding#generation` to be dated by, and it was the one
    # thing a stale warning could land on top of (`024.342`).
    def publish_findings(uri, findings, document: nil, generation: nil, configuration: nil)
      @publish_state_mutex.synchronize do
        # A settings change need not move the document or index. Compare
        # the actual snapshot, including for empty results and A -> B -> A.
        return false if configuration && !configuration.equal?(@diagnostics_configuration)

        open_document = @document_store.fetch(uri: uri)
        version = document&.version
        if version
          return false if open_document.nil?
          return false unless document.buffer_id == open_document.buffer_id
          return false if version > open_document.version

          # Remembered *per buffer*, not per uri. A version is chosen by
          # the client and is only meaningful inside one buffer -- which
          # is the whole reason this funnel takes the document -- and
          # that is exactly as true of the version it is compared
          # against. Keyed by uri alone, a client reopening a file
          # without closing it, numbering the new buffer below the old,
          # had every edit refused until it passed where the previous
          # buffer left off (`024.113`).
          last_buffer, last_version, last_generation = @last_published_version[uri]
          same_buffer = last_buffer == document.buffer_id
          return false if same_buffer && last_version && version < last_version

          # **Two answers about one version are ordered by what was known
          # when each was computed.** The repeat is deliberate and stays:
          # a later pass usually knows more, not less -- the Agent has
          # answered, routes have arrived -- and refusing it would switch
          # correction off. What was missing is that the *slower* one won,
          # so a `*_path` report made before routes arrived landed after
          # the corrected one on any file slow enough to analyse
          # (`024.97`).
          #
          # `generation` is what the engine already tracks for this, on
          # every `Finding`. A publish that carries none -- an empty list,
          # the ordinary "this file is clean now" -- has nothing to be
          # dated by and is never refused on this ground.
          generation = findings.filter_map(&:generation).max
          if same_buffer && version == last_version && generation && last_generation && generation < last_generation
            return false
          end

          @last_published_version[uri] = [document.buffer_id, version, generation || last_generation]
        elsif open_document
          return false
        else
          # **The disk half, which had no ordering at all.** The only
          # check here was the `elsif` above -- that nobody has the file
          # open -- so a result computed before a newer one landed after
          # it, and a result computed before a deletion landed after the
          # clear that deletion sent. The Problems panel then holds
          # findings about a file that is gone, and nothing publishes for
          # that uri again: `WorkspaceDiagnostics#publish_for` returns
          # early on a path that no longer exists.
          #
          # Same rule as the buffer half above, for the same reason:
          # strictly older is refused, equal is allowed because a later
          # pass usually knows more. `#clear_findings` writes the
          # generation it cleared at, so a result from before it loses.
          # A caller that states no generation is not dated and is never
          # refused on this ground. When this was written that described
          # every caller; since `024.344` and `024.345` **every production
          # caller dates its result**, and the undated branch is reachable
          # only from a spec or a direct call -- a cold review probed it
          # that way and briefly read the old behaviour as unfixed. Found
          # by the 2026-09-05 critical review, R06.
          last_disk, cleared = @last_disk_generation[uri]
          if generation && last_disk
            return false if generation < last_disk
            # A clear is the news that whatever was published for this uri
            # is void. A result carrying the same generation as that
            # publish was computed before the clear, so it loses -- which
            # is the *only* place the equal case differs from the buffer
            # half's, and it differs because a deletion is not "a later
            # pass knows more".
            return false if cleared && generation <= last_disk
          end

          @last_disk_generation[uri] = [generation, nil] if generation
        end

        write_diagnostics(uri, findings, version)
        true
      end
    end

    # Clearing a file's diagnostics, and forgetting what it was at. Called
    # when a buffer closes and when a file leaves the workspace. Under the
    # same lock as a publish, so it cannot be interleaved with one.
    def clear_findings(uri)
      @publish_state_mutex.synchronize do
        @last_published_version.delete(uri)
        # **Marked, not deleted.** A clear is the news that this file's
        # findings are void; forgetting the uri let a result computed
        # before the clear land after it and put them back. The mark keeps
        # the generation that *was* published and records that it has been
        # cleared, so anything at or below it loses -- and no arithmetic
        # is done on a clock this method does not own. A genuinely later
        # pass, the file having been recreated, carries a higher
        # generation and still wins.
        # **Dated by the index, floored by what was published.** Keeping
        # only the last published generation was not enough: a clear with
        # nothing published before it recorded `nil` and refused nothing,
        # and a result one generation *above* the last publish still
        # landed. The index generation is the clock these generations come
        # from -- `WorkspaceIndex#remove_file` bumps it, and this method's
        # caller on the deletion path runs `remove_index_contribution`
        # first -- so any result computed before the removal carries a
        # generation strictly below it. Found by cold review.
        last_disk, = @last_disk_generation[uri]
        @last_disk_generation[uri] = [[last_disk, @workspace_index.generation].compact.max, :cleared]
        write_diagnostics(uri, [], nil)
      end
    end

    def write_diagnostics(uri, findings, version)
      @writer.write_message(
        jsonrpc: JSONRPC_VERSION, method: "textDocument/publishDiagnostics",
        params: { uri: uri, version: version, diagnostics: findings.map { |f| to_lsp_diagnostic(f) } }
      )
    end

    # The same analysis the buffer path runs, minus the notification: the
    # workspace pass owns when and whether to publish, because it also
    # owns the decision to abandon a superseded pass mid-file (0.2.0).
    #
    # `assigned_ivars:` included, for the same reason it is on the buffer
    # path. The pass visits `.erb` as well as `.rb`, and
    # `unassigned_ivar_findings` returns [] when the context does not
    # carry it -- so leaving it out silently switched that check off for
    # every view nobody had open, which is most of them. It is the same
    # call in the same place inside the snapshot, so the two paths cannot
    # answer differently about one view.
    def workspace_findings_for(document)
      @ancestry_registry.activate! if agent_manager_ready?(@agent_manager)
      ensure_gem_index
      configuration = @publish_state_mutex.synchronize { @diagnostics_configuration }
      with_index_snapshot do
        context = diagnostics_semantic_context.with(assigned_ivars: assigned_ivars_for(document.uri, document), given: certainly_given(document.uri))
        # **The generation travels with the findings, and not inside
        # them.** An empty result -- "this file is clean now" -- carries
        # no `Finding#generation` to be dated by, and it is the answer a
        # stale warning could most easily land on top of. Read from the
        # context that computed it, inside the same snapshot, so the two
        # cannot describe different moments (`024.342`).
        findings = @diagnostics_engine.analyze(document: document, semantic_context: context, configuration: configuration)
        [[findings, configuration], context.generation]
      end
    ensure
      # `analyze` *records* the ancestries it had to defer on; something
      # has to ask. The buffer path drains in its own `ensure` and this
      # one did not, so a receiver deferred in an unopened file waited
      # until an open buffer happened to trigger a drain -- which, on a
      # workspace where nothing is open, is never.
      begin
        answer_pending_ancestry_questions
      rescue StandardError => e
        @logger.error("failed to ask the Runtime Agent about pending ancestries: #{e.class}: #{e.message}")
      end
    end

    # One file, analyzed on a background thread. The pass's own generation
    # is not claimed here: this is not a workspace pass and must not
    # supersede one that is running.
    def publish_workspace_diagnostics_later(uri)
      @background_tasks.track_thread(Thread.new do
        @workspace_diagnostics.publish_for(uri)
      rescue StandardError => e
        @logger.error("failed to publish diagnostics for #{uri}: #{e.class}: #{e.message}")
      end)
    end

    # Every reason the whole workspace's answers could have changed at
    # once -- most importantly the Runtime Agent becoming ready, since the
    # unknown-method check defers rather than guesses without one, and a
    # file analyzed before that point is under-reported until something
    # asks again. Supersedes any pass still running.
    # Coalesced, not restarted. A pass drains the ancestry questions each
    # file raises, and an installed answer republishes -- which used to
    # start a fresh pass from file 0 while this one was mid-walk. It
    # terminated, because an answered name is never re-asked, but the
    # redundant work grew with the workspace: five passes over 30 files,
    # twenty-five over 150, each re-taking the index mutex the request
    # path needs. A request arriving while a pass runs now means "run once
    # more when this one is done" (024.14's direction).
    def start_workspace_diagnostics
      should_start = @workspace_pass_mutex.synchronize do
        @workspace_pass_requested = true
        if @workspace_pass_running
          false
        else
          @workspace_pass_running = true
        end
      end
      return unless should_start

      @background_tasks.track_thread(Thread.new { drive_workspace_passes })
    end

    def drive_workspace_passes
      loop do
        keep = @workspace_pass_mutex.synchronize do
          if @workspace_pass_requested
            @workspace_pass_requested = false
            true
          else
            # Cleared inside the same lock the requester tests, so a
            # request arriving as this loop ends cannot be dropped.
            @workspace_pass_running = false
            false
          end
        end
        break unless keep

        run_one_workspace_pass
      end
    rescue *FAILURES => e
      @logger.error("workspace diagnostics pass failed: #{e.class}: #{e.message}")
      @workspace_pass_mutex.synchronize { @workspace_pass_running = false }
    end

    def run_one_workspace_pass
      generation = @workspace_diagnostics.begin_pass
      # Sorted, because the pass stops at a cap and so *which* files it
      # reaches is part of the answer. `uris_by_source` is the index's
      # own insertion order, and `replace_file` moves a file to the end
      # of it whenever the content changes -- so without an order here,
      # saving one file changes which files past the cap are never
      # reported. The pass's own traversal, not a seventh reader of
      # shared state (024.15).
      uris = @workspace_index.uris_by_source(:disk).sort
      return if uris.empty?

      outcome = @workspace_diagnostics.run(uris, generation)
      # The cap is what stops an unbounded pass on a monorepo, and the
      # files past it get no diagnostics. Saying so in the log is the
      # difference between a bounded answer and a quietly partial one --
      # `WorkspaceDiagnostics` records `truncated` for a caller to
      # report, and until now no caller read the outcome at all.
      if outcome.truncated
        @logger.warn("workspace diagnostics stopped after #{outcome.analyzed} files of #{uris.size}; " \
                     "the rest are not reported")
      end
    end

    # The unknown-method check cannot judge a receiver whose ancestry only
    # the running application knows, so it records the question instead of
    # guessing and the answer is fetched here, off the transport thread
    # (024.R5). Everything open is answered again once it lands, for the
    # same reason routes and models are: the document was diagnosed
    # against an answer that has since arrived, and editing the file
    # should not be what corrects it.
    def answer_pending_ancestry_questions
      return unless @ancestry_registry.pending?
      # Giving up means giving up asking, not just giving up waiting. The
      # failure path re-queues its names, so the queue stays non-empty
      # forever after a give-up -- without this every later publish spawns
      # another worker to block for the full timeout against an Agent
      # already known not to answer, warning each time and holding the
      # Agent's single request lock away from routes and models.
      return unless @ancestry_registry.active?

      manager = @agent_manager
      return unless agent_manager_ready?(manager)

      # Diagnostics are republished for every open document, and each one
      # comes back through here -- without a single-flight guard a batch
      # of questions would spawn one thread per open buffer, all racing
      # for the same drain and all but one finding it empty.
      return unless claim_ancestry_question_slot

      begin
        worker = Thread.new { run_ancestry_questions(manager) }
      rescue StandardError
        # The slot is held by :claiming, which no worker will ever release
        # because no worker exists -- without this every deferred receiver
        # would stay silent for the rest of the session.
        discard_ancestry_question_claim
        raise
      end
      adopt_ancestry_question_worker(worker)
      @background_tasks.track_thread(worker)
    end

    # Drains until the queue is empty rather than once, because this is the
    # only thing that ever asks. Every other caller bows out on the
    # single-flight guard -- including the ones this method's own
    # #republish_open_diagnostics triggers -- so a question raised while a
    # fetch was in flight had nobody left to carry it, and the check stayed
    # silent for that receiver until the user edited the buffer.
    #
    # Found by independent review, and not theoretical: opening two
    # documents back to back (what VS Code does at startup, restoring every
    # editor at once) left the second one's unknown-method check disabled
    # for the session, and made the shipped G2 capability example fail
    # whenever the suite's random order did not happen to leave a gap
    # between the two.
    #
    # Terminates because #install writes an entry for every name it was
    # asked about and #request skips answered names, so each pass answers
    # at least one name that will never be asked again, out of the finite
    # set of receivers in the open documents.
    def run_ancestry_questions(manager)
      epoch = @ancestry_registry.epoch
      drained_everything = false
      loop do
        names = @ancestry_registry.drain_pending
        if names.empty?
          drained_everything = true
          break
        end

        result = manager.fetch_ancestors(names)
        # Put them back rather than dropping them: they have already left
        # the queue, so without this one timeout silences those receivers
        # for the rest of the session. Recording them as absent instead
        # would be a wrong answer that never expires, which is worse.
        # Logged for the same reason a failed routes or models fetch is --
        # a degraded Agent must not look like a working one.
        #
        # `drained_everything` stays false, which is what stops the retry
        # from becoming perpetual: see the ensure below.
        unless result
          @logger.warn("failed to fetch ancestors from Runtime Agent for #{names.join(', ')}; will ask again")
          names.each { |name| @ancestry_registry.request(name) }
          give_up_on_ancestry_questions if @ancestry_registry.note_failure(epoch: epoch)
          break
        end

        # Discarded rather than installed if the Agent was restarted while
        # this was in flight: the answers describe a process that no longer
        # exists, and installing them would both mark the registry active
        # and keep them for the session, since answered names are never
        # re-asked. The epoch is tested inside the registry's own lock,
        # because testing it out here leaves a window for #reset to land
        # between the test and the write.
        @ancestry_registry.install(
          object_ancestors: result[:objectAncestors] || [],
          classes: names.to_h { |name| [name, (result[:classes] || {})[name.to_sym]] },
          epoch: epoch
        )
        republish_open_diagnostics
      end
    rescue StandardError => e
      # Every other Agent-touching background path in this file reports its
      # own failures, and this one has more reason to: the names it drained
      # are already out of the queue, so dying quietly silences those
      # receivers for the session with nothing said about why.
      @logger.error("failed to ask the Runtime Agent for ancestors: #{e.class}: #{e.message}")
    ensure
      release_ancestry_question_slot
      # Only after a pass that ended by emptying the queue. A question
      # raised between that last drain and the release above found the slot
      # still taken and bowed out, so nobody was left to carry it -- this
      # picks it up rather than waiting for whatever the user does next.
      #
      # Deliberately NOT after a failed fetch, which re-queues its names:
      # that pairing is a perpetual motion machine. It became one when the
      # ancestry fetch stopped degrading the Agent on a timeout, which had
      # been the only thing ending the cycle -- measured at ~19,000 worker
      # threads a second against an Agent that answers nothing. A failure
      # now waits for the next real diagnostics run, which is bounded by
      # what the user actually does.
      if drained_everything
        begin
          answer_pending_ancestry_questions
        rescue StandardError => e
          @logger.error("failed to re-ask the Runtime Agent for ancestors: #{e.class}: #{e.message}")
        end
      end
    end

    # Same intent as #claim_model_refresh_slot -- every queued thread would
    # fetch exactly the same thing, since whoever runs drains the whole
    # pending set -- but the claim happens on the transport thread and the
    # work happens on another, so the slot cannot simply hold
    # `Thread.current`. It holds :claiming for the moment between the two,
    # then the worker itself, whose liveness is what lets a thread killed
    # during shutdown release the slot rather than wedge it.
    def claim_ancestry_question_slot
      @refresh_state_mutex.synchronize do
        worker = @ancestry_question_worker
        next false if worker == :claiming || worker&.alive?

        @ancestry_question_worker = :claiming
        true
      end
    end

    def adopt_ancestry_question_worker(worker)
      @refresh_state_mutex.synchronize do
        @ancestry_question_worker = worker if @ancestry_question_worker == :claiming
      end
    end

    def release_ancestry_question_slot
      @refresh_state_mutex.synchronize do
        @ancestry_question_worker = nil if @ancestry_question_worker == Thread.current
      end
    end

    # An Agent that is `ready?` but has stopped answering -- hung, stopped
    # in a debugger, thrashing -- is the one state nothing else notices.
    # The ancestry fetch deliberately does not degrade the manager on a
    # timeout (one slow answer about one class is not worth tearing down
    # routes, models and completion), and the retry is deliberately not
    # automatic, so without this the check would simply defer forever and
    # go silent with nobody concluding anything.
    #
    # The counting itself belongs to the registry, together with the epoch
    # it is about: kept here it survived an Agent restart, so a fresh Agent
    # inherited the previous one's failures. Only the report is Server's.
    # The Agent is left alone either way -- only the ancestry question
    # gives up, falling back to the static reading, which is exactly what
    # "no Agent" already means for this check.
    def give_up_on_ancestry_questions
      @logger.warn(
        "Runtime Agent has not answered #{Runtime::AncestryRegistry::FAILURE_LIMIT} ancestry requests; " \
        "falling back to static analysis for unknown-method checks"
      )
    end

    def discard_ancestry_question_claim
      @refresh_state_mutex.synchronize do
        @ancestry_question_worker = nil if @ancestry_question_worker == :claiming
      end
    end

    DIAGNOSTIC_SEVERITY = { error: 1, warning: 2, information: 3, hint: 4 }.freeze

    # Stamped on everything this server publishes, and read back by
    # `#code_action_result` -- which switched on `code` alone, so a
    # diagnostic another extension published carrying one of these three
    # codes was offered an edit computed from this engine's model of the
    # file.
    DIAGNOSTIC_SOURCE = "ovallsp"

    def to_lsp_diagnostic(finding)
      {
        range: finding.range, severity: DIAGNOSTIC_SEVERITY.fetch(finding.severity, 2), code: finding.code,
        source: DIAGNOSTIC_SOURCE, message: finding.message, relatedInformation: finding.related_information
      }
    end

    # Task 020: `OvalLSP: Show Environment Diagnostics`/status bar. Polled by
    # the client rather than pushed as notifications -- simpler than
    # threading a push-on-every-transition mechanism through Cold Index's
    # and the Agent bootstrap's own background threads, and a request the
    # client can send whenever its own UI needs a fresh read (after
    # startup, on an interval, or right before showing the status bar
    # tooltip) is just as useful for "見える化" purposes as a live push
    # would be. One of: "indexing" (Cold Index still walking the
    # workspace), "ready-rails" (a live, responding Runtime Agent),
    # "agent-unavailable" (an Agent bootstrap was attempted -- the
    # workspace is trusted and looks like a Rails app -- but it's not
    # currently responding), or "ready-static" (no Agent attempt at all:
    # untrusted workspace, or not a Rails app).

    # `024.R7`. Asked once, when an Agent becomes ready, and never on the
    # request path: the payload is hundreds of kilobytes -- 938 KB and
    # 2,098 classes measured against this repository's own Rails fixture.
    #
    # **Nothing reads it to decide an answer yet.** It is held and
    # reported, and the half that makes a gem class *closed* is a separate
    # change: closedness and members have to arrive together, and turning
    # silence into reports across every Rails file owes a corpus run with
    # a control that this repository has no Agent-backed corpus tool for.
    # `024.R7` carries what is left.
    # Beside `@ancestry_registry.activate!`, because that is where
    # "is there a running application to ask" is already decided, and
    # because both paths that answer a document run through it.
    #
    # The first version called this once, from the bootstrap's own
    # success branch -- a path the shared E2E client does not take, so
    # the index loaded in some sessions and not others and the
    # capability was off in the one that mattered. Idempotent and
    # asked-once, rather than placed once.
    def ensure_gem_index
      return if @gem_index_loaded
      return unless agent_manager_ready?(@agent_manager)

      # **Set when there is an index, not when one is asked for.** This
      # was the other way round, and `#load_gem_index` returns quietly
      # on a nil payload -- which is what a slow or busy Agent gives
      # back. So one timeout at boot left the index empty and this guard
      # refusing to try again, and 0.3.0's whole gem-backed check was
      # off until the editor restarted.
      @gem_index_loaded = load_gem_index
    end

    # Dropped rather than re-fetched here. The restart runs on its own
    # thread and the new Agent is not ready yet; `#ensure_gem_index` asks
    # again on the next document that needs one, which is the path a cold
    # start already takes.
    #
    # Assigned through `#gem_index=` the same way `#load_gem_index` does,
    # rather than guarded by `respond_to?`: the two must install an index
    # the same way, and a guard here that the assignment ten lines below
    # does not have would be a guard no input can reach.
    def reset_gem_index
      @gem_index_loaded = false
      @gem_index = Semantic::GemIndex.empty
      @hierarchy_index.gem_index = @gem_index
    end

    def load_gem_index
      # `respond_to?` rather than a rescue: a manager that cannot answer
      # this question is not a failure to contain, it is a manager from
      # before the question existed -- and the republish this sits in
      # front of is what re-answers every open document once the Agent
      # is ready. A NoMethodError here took that republish down with it.
      return unless @agent_manager.respond_to?(:fetch_gem_index)

      payload = @agent_manager.fetch_gem_index
      # `false`, and said out loud. The caller reads it as "there is no
      # index yet", which is the difference between a fetch that failed
      # and a session that already has one.
      if payload.nil?
        @logger.info("gem index: the Agent answered nothing; will ask again")
        return false
      end

      @gem_index = Semantic::GemIndex.from_agent(payload)
      # Into the stack that is already running, which is the only place
      # it changes an answer. Holding it on the server alone is what the
      # first version did, and the capability it exists for stayed off.
      @hierarchy_index.gem_index = @gem_index
      @logger.info("gem index: #{@gem_index.size} class(es) from the running application")
      true
    end

    def status_result(_params)
      state =
        if @cold_indexing
          "indexing"
        elsif agent_manager_ready?(@agent_manager)
          "ready-rails"
        elsif @agent_manager
          "agent-unavailable"
        else
          "ready-static"
        end

      # `referenceIndexGeneration` is here so a check can assert that
      # an operation did **not** rebuild the reference index --
      # `documentHighlight` is answered from the open file alone, and
      # the only way to say so from outside is to watch this not move.
      { state: state, referenceIndexGeneration: @reference_index.generation,
        gemIndexClasses: @gem_index.size }
    end

    # `OvalLSP: Restart Rails Agent` -- reuses the exact same
    # #restart_agent already wired to Gemfile.lock/initializer file-watch
    # triggers, just invoked on explicit user request instead. Runs on
    # its own background thread (inside #restart_agent), so this request
    # itself returns immediately rather than blocking on however long a
    # full Rails boot takes.
    def restart_agent_result(_params)
      # A user-initiated restart always gets a fresh attempt, regardless
      # of how many *automatic* attempts were already exhausted --
      # "manual restart" is its own capability (Task 022), not gated by
      # the automatic backoff's own crash-loop cap.
      @agent_supervisor.reset
      cancel_scheduled_agent_retries
      # The Agent executes the workspace's own Rails and Bundler code,
      # which is the thing trust gates, and `#restart_agent` is where that
      # is asked now (`024.74`) -- it answers nil for a refusal. This used
      # to ask on its behalf, one level up from the spawn.
      return { acknowledged: false, reason: "workspace not trusted" } if restart_agent.nil?

      { acknowledged: true }
    end

    # `OvalLSP: Re-index Workspace` -- re-runs Cold Index exactly as it ran
    # at startup. Idempotent: ColdIndexer/WorkspaceIndex#replace_file's
    # own per-uri replace semantics mean re-walking the workspace a
    # second time simply refreshes every file's declarations in place,
    # never duplicates them.
    def reindex_workspace_result(_params)
      start_cold_index
      { acknowledged: true }
    end

    def diagnostics_semantic_context
      Diagnostics::SemanticContext.new(
        workspace_index: @workspace_index, hierarchy_index: @hierarchy_index, method_resolver: @method_resolver,
        local_inferencer: @local_inferencer, model_registry: @model_registry, route_registry: @route_registry,
        signatures: @signatures, generation: @workspace_index.generation, ancestry_registry: @ancestry_registry
      )
    end

    def diagnostics_configuration_from(params)
      options = params.is_a?(Hash) && params[:initializationOptions]
      options = {} unless options.is_a?(Hash)
      mode = options[:diagnosticsMode]
      mode = mode.to_sym if mode.is_a?(String)
      mode = :safe unless Diagnostics::Configuration::MODES.include?(mode)
      Diagnostics::Configuration.new(mode: mode, severities: options[:diagnosticSeverities])
    end

    def update_configuration(params)
      settings = params.is_a?(Hash) && params[:settings]
      return unless settings.is_a?(Hash)

      options = settings[:ovallsp]
      return unless options.is_a?(Hash)

      diagnostics = options[:diagnostics]
      return unless diagnostics.is_a?(Hash)

      @publish_state_mutex.synchronize do
        current = @diagnostics_configuration
        replacement = Diagnostics::Configuration.new(mode: current.mode, severities: diagnostics[:severities])
        return if replacement == current

        @diagnostics_configuration = replacement
      end
      @document_store.open_documents.each { |document| note_analysis_needed(document.uri) }
      start_workspace_diagnostics
    end

    DEFAULT_OBSERVATION_TEST_COMMAND = %w[bundle exec rspec].freeze

    # The project may be on another Ruby than the one running this, and its
    # gems are where that one keeps them.
    def gem_homes_from(params)
      options = params.is_a?(Hash) && params[:initializationOptions]
      paths = options.is_a?(Hash) ? Array(options[:gemPaths]).grep(String).select { |path| File.absolute_path?(path) } : []
      paths.empty? ? Gem.path : paths
    end

    def observation_test_command_from(params)
      options = params && params[:initializationOptions]
      command = options.is_a?(Hash) ? options[:observationTestCommand] : nil
      valid_test_command?(command) ? command : DEFAULT_OBSERVATION_TEST_COMMAND
    end

    def valid_test_command?(command)
      command.is_a?(Array) && !command.empty? && command.all? { |part| part.is_a?(String) }
    end

    # Task 019, `OvalLSP: Run Tests with Type Observation` -- explicit
    # opt-in only, never triggered by anything else this Server does on
    # its own ("opt-in時だけ観測runnerが起動する"). Synchronous: a real
    # test suite run can take anywhere from seconds to minutes, and this
    # request's whole point is to run one, so unlike every other request
    # this Server answers, blocking the LSP loop for its duration is the
    # expected, accepted cost of what the user explicitly asked for --
    # the client is expected to show its own "running…" affordance for
    # the request's duration, not to expect a fast reply.
    def run_observed_tests_result(params)
      # This runs a command, and `testCommand` lets the caller choose it.
      # `valid_test_command?` constrains its *shape*, never its meaning --
      # `["curl", "..."]` is a well-shaped command. Trust is what decides
      # whether running the workspace's code is allowed at all.
      return { sampleCount: 0, methodCount: 0 } unless trusted_for_execution?("running observed tests")

      override = params.is_a?(Hash) ? params[:testCommand] : nil
      command = valid_test_command?(override) ? override : @observation_test_command

      results = @observation_runner.run(command: command.first, args: command[1..], workspace_root: @workspace_root)

      # `nil` is Runner's "this run produced no outcome at all" (see its
      # own docs) -- a command that couldn't start, was killed on
      # timeout, or died without observing anything -- as opposed to `[]`,
      # "the suite ran and genuinely observed nothing". Store#replace_run
      # is a full generation swap, so conflating the two would let one
      # broken run silently destroy every signature the user had already
      # accumulated. Report the honest zero counts for *this* run, but
      # leave the last-known-good evidence exactly where it is (the same
      # resolution Task 008.6 applied to RailsBootstrap's own
      # `fetch_all_models || []`).
      return { sampleCount: 0, methodCount: 0 } if results.nil?

      @observation_store.replace_run(results)
      invalidate_stale_observations

      { sampleCount: results.sum(&:samples), methodCount: results.size }
    end

    def clear_observed_types_result(_params)
      @observation_store.clear
      nil
    end

    # Task 019, `OvalLSP: Show Type Evidence` -- deliberately its own
    # request rather than folded into `ovallsp/explainType`'s own response
    # shape: several existing specs assert `explainType`'s result via
    # exact Hash equality (`{type: "..."}`), so adding a field there
    # unconditionally would break every one of them for a feature most
    # callers never opt into.
    def show_type_evidence_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return nil unless document && summary

      symbol_id, = symbol_id_and_range_at(document, summary, uri, params.fetch(:position))
      return nil unless symbol_id

      evidence = @observation_store.evidence_for(symbol_id)
      return nil unless evidence

      {
        parameterTypes: evidence.parameter_types.map(&:to_s), returnType: evidence.return_type.to_s,
        samples: evidence.samples, confidence: "low"
      }
    end

    # "code fingerprint変更時に古い観測をstale化する" / "source変更後に
    # 古い観測を使用しない" -- run on every successful #reindex, so an
    # edit to a method that was previously observed drops its (now
    # possibly-inaccurate) evidence immediately, not just the next time
    # someone happens to ask for it. The empty-store check keeps this
    # exactly zero-cost on the overwhelmingly common path (observation
    # is opt-in and off by default -- "observation disabled by default"),
    # not just cheap: no file I/O at all happens unless at least one
    # method has ever actually been observed.
    def invalidate_stale_observations
      symbol_ids = @observation_store.tracked_symbol_ids
      return if symbol_ids.empty?

      fingerprints = symbol_ids.to_h { |symbol_id| [symbol_id, current_observation_fingerprint(symbol_id)] }
      @observation_store.invalidate_changed(fingerprints)
    end

    def current_observation_fingerprint(symbol_id)
      uri, declaration = @workspace_index.declarations_with_uri(symbol_id).first
      return nil unless uri

      line = declaration.location[:start][:line] + 1

      # "Open Buffer優先" (WorkspaceIndex, Task 008.6-3) applies here
      # too: an unsaved edit must invalidate stale evidence immediately,
      # which reading only the on-disk file (below) could never see.
      document = @document_store.fetch(uri: uri)
      return Observation::Fingerprint.for_content_and_line(document.text, line) if document

      path = UriUtil.to_path(uri)
      return nil unless path && File.file?(path)

      Observation::Fingerprint.for_file_and_line(path, line)
    rescue StandardError
      nil
    end

    # What is known of who refers to what is of the workspace as it was.
    def mark_reference_index_dirty
      @reference_state_mutex.synchronize { @reference_dirty_token += 1 }
    end

    # **References are found by name, when a name is asked for.** Working out
    # what every call in the workspace is of takes as long as inferring every
    # file, and one question is about one name: the files that do not write it
    # are not read. What was found stays found until anything it was found
    # from changes.
    #
    # Resolution happens outside the short state lock; the comparison keeps a
    # concurrent Cold Index or didChange from being answered from an older
    # snapshot.
    def find_references_named(kind, name)
      wanted = [(kind if NAMED_APART.include?(kind)), Semantic::ReferenceIndex.word(name)]
      @reference_rebuild_mutex.synchronize do
        loop do
          state = reference_state
          unless state == @references_found_in
            @reference_index.clear
            @reference_names_found.clear
            @references_found_in = state
          end
          break if @reference_names_found.include?(wanted)

          found = resolve_references_named(*wanted)
          next unless reference_state == state

          found.each { |uri, references| @reference_index.add(uri: uri, references: references) }
          @reference_names_found << wanted
        end
      end
    end

    def resolve_references_named(apart, word)
      summaries = @file_summaries.dup
      names = apart ? [word] : spellings_of(word, summaries.each_value)
      summaries.each_with_object({}) do |(uri, summary), found|
        candidates = summary.reference_candidates.select do |candidate|
          (candidate.kind if NAMED_APART.include?(candidate.kind)) == apart && names.include?(Semantic::ReferenceIndex.word(candidate.name))
        end
        next if candidates.empty?

        document = analyzable_document(@document_store.fetch(uri: uri) || load_document_from_disk(uri))
        next unless document

        found[uri] = @reference_resolver.resolve(document, candidates, uri: uri, generation: @reference_index.generation)
      rescue StandardError => e
        @logger.error("failed to resolve references for #{uri}: #{e.class}: #{e.message}")
      end
    end

    # A local or a keyword called `name` has nothing to do with the many
    # methods that are, and is not to wait for them.
    NAMED_APART = %i[local_variable keyword].freeze
    private_constant :NAMED_APART

    # What a call may be written as and be of a method called `word`.
    def spellings_of(word, summaries)
      names = Set[word, "#{word}_path", "#{word}_url"]
      names << "new" if word == "initialize"
      aliases = summaries.flat_map(&:alias_facts)
      loop do
        more = aliases.select { |fact| names.include?(Semantic::ReferenceIndex.word(fact.old_name)) }
                      .map { |fact| Semantic::ReferenceIndex.word(fact.new_name) }
        return names if names.superset?(more.to_set)

        names.merge(more)
      end
    end

    def reference_state
      [@reference_state_mutex.synchronize { @reference_dirty_token }, reference_semantic_generation]
    end

    def reference_semantic_generation
      [
        @workspace_index.generation,
        @signatures.generation,
        @model_registry.generation,
        @route_registry.generation,
        @observation_store.generation,
        @generated_method_index.generation
      ]
    end

    # A summary names the methods and constants it leaned on, and that is
    # not everything it leaned on: a method that did not exist yet, a
    # class's superclass, a macro, a variable another method now mentions.
    # When one of those changes, everything the workspace was found to
    # answer is asked again; otherwise only what leaned on a body that did.
    # A keystroke in one method leaves its neighbours' answers standing.
    def invalidate_summaries_for(uri, before, after, reshaped)
      return @method_summary_store.clear_workspace if reshaped

      earlier, later = [before, after].map { |side| side.to_set { |found| [found.symbol_id, found.body_source] } }
      gone = earlier - later
      come = later - earlier
      @method_summary_store.invalidate((gone + come).map(&:first).uniq + assigned_differently(gone, come),
                                       before: before.group_by(&:symbol_id).transform_values { |found| [uri, found] })
    end

    # The variables a method assigns now and did not before, or the reverse:
    # whoever asked what one of them holds has another method to ask.
    def assigned_differently(gone, come)
      (assigned_in(gone) ^ assigned_in(come)).map { |_, name| [:variable, name] }.uniq
    end

    def assigned_in(bodies)
      bodies.flat_map do |id, body|
        text = body.to_s
        text.scan(/@{1,2}[a-zA-Z_]\w*/).uniq.select { |name| Inference::MemberVariables.assigns?(text, name) }.map { |name| [id, name] }
      end.to_set
    end

    def generated_shape(summary) = (summary&.generated_method_facts || []).map { |fact| fact.with(source_location: nil) }.to_set

    # The installed gems, read and indexed behind everything else: what
    # makes `params`, a superclass's methods and a jump into a gem work
    # with no Rails application running.
    def start_library_index(requires: nil)
      root = @workspace_root
      return index_required_gems if requires.nil? && !Library::Session.locked?(root)

      @background_tasks.track_thread(Thread.new do
        changed = @library.load(root, requires: requires)
        republish_open_diagnostics if read_gem_signatures || changed
      rescue StandardError => e
        @logger.error("failed to index installed gems: #{e.class}: #{e.message}")
      end)
    end

    def read_gem_signatures
      return false if gem_signature_paths == @gem_signature_paths

      @index_mutation_mutex.synchronize do
        @gem_signature_paths = gem_signature_paths
        reload_signatures
      end
      true
    end

    def gem_signature_paths = @library.signature_paths(@signatures.stdlib_library_names)

    # A workspace with no lockfile uses the gems its files require, which is
    # known once every file has been read and changes as they are edited.
    def index_required_gems
      generation = @workspace_index.generation
      return if !@cold_index_complete || @requires_read_at == generation || Library::Session.locked?(@workspace_root)

      @requires_read_at = generation
      required = @index_mutation_mutex.synchronize { required_features }
      return if required == @required_features

      start_library_index(requires: @required_features = required)
    end

    def required_features
      # The runner loads RSpec for a spec, which therefore never does.
      specs = @file_summaries.each_key.any? { |uri| uri.end_with?("_spec.rb") }
      @file_summaries.each_value.flat_map(&:requires).concat(specs ? ["rspec"] : []).uniq.sort
    end

    # Cold Index (docs/design/tasks/008.5-runtime-and-index-corrections.md):
    # indexes the workspace from disk after initialize, so files nobody
    # has opened yet (a controller behind a view opened first, a model
    # nobody's touched this session) are still resolvable. Unlike the
    # Agent, this needs no trust check — reading and parsing local Ruby
    # source executes none of it, unlike booting the workspace's own Rails
    # app does.
    def start_cold_index
      return if @cold_indexing

      root = @workspace_root
      parser_service = @parser_service
      workspace_index = @workspace_index
      hierarchy_index = @hierarchy_index
      document_store = @document_store
      logger = @logger
      cache_store = build_cache_store
      existing_disk_uris = workspace_index.uris_by_source(:disk)

      @cold_index_complete = false
      @cold_indexing = true
      @background_tasks.track_thread(Thread.new do
        ColdIndexer.new(root: root, parser_service: parser_service, workspace_index: workspace_index,
                        document_store: document_store, logger: logger,
                        cache_store: cache_store, on_summary: method(:apply_cold_summary),
                        on_complete: lambda { |result|
                          sweep_deleted_cold_files(existing_disk_uris, result.seen_uris) if result.complete
                          # Bumped under the same lock every other
                          # mutation site uses. Outside it, a dispatch
                          # thread already holding the lock could finish a
                          # full-workspace reference resolution, observe
                          # the token move at install time, and throw the
                          # whole pass away -- a doubled O(workspace)
                          # rebuild on exactly the "just cold-indexed a
                          # large repo" path.
                          @index_mutation_mutex.synchronize do
                            @cold_index_complete = result.complete
                            mark_reference_index_dirty
                          end
                          refresh_source_models
                          # Now, not earlier: a file analyzed before the
                          # rest of the workspace is indexed resolves
                          # against a half-built index and reports
                          # mistakes that are only missing knowledge.
                          # Not while the Agent's bootstrap is still in
                          # flight: the unknown-method check defers only
                          # once there is an Agent to defer to, and
                          # publishing its static fallback for the whole
                          # project -- then correcting it a boot later --
                          # is a Problems panel full of findings about
                          # working code. The bootstrap starts the pass
                          # itself when it settles, ready or not.
                          start_workspace_diagnostics unless @agent_bootstrap_pending
                          index_required_gems
                        }).run
      rescue StandardError => e
        logger.error("cold index failed: #{e.class}: #{e.message}")
      ensure
        @cold_indexing = false
      end)
    end

    # **The first index does not queue dependents** (`024.344`). A file it
    # has not seen has no previous declarations, so every cold summary
    # with a `def` in it read as a declaration change and queued every
    # open document -- and `#run` drains whenever the input is quiet, so
    # during a cold index of a large repository every client message cost
    # a full re-analysis of everything open. A regression the commit that
    # added the queueing introduced, found by cold review.
    #
    # The pass has its own ending: `on_complete` marks the reference index
    # dirty and requests the workspace diagnostics, which is the one place
    # "the first index changed what is known" belongs.
    def apply_cold_summary(_uri, _document, summary)
      apply_file_summary(summary, queue_dependents: false)
    end

    def apply_file_summary(summary, queue_dependents: true)
      declarations_changed = false
      applied = @index_mutation_mutex.synchronize do
        previous_declarations = @workspace_index.declarations_for_uri(summary.uri)
        # **Read before the store overwrites it.** The first version asked
        # `@file_summaries[summary.uri]` *after* assigning, so both sides
        # of the comparison were the new summary and no ancestor or alias
        # change could ever differ -- the three examples it was added for
        # all failed.
        previous_summary = @file_summaries[summary.uri]
        next false unless @workspace_index.replace_file(summary)

        @hierarchy_index.replace_file(summary)
        @file_summaries[summary.uri] = summary
        declarations_changed = dependable_shape(previous_declarations, previous_summary) !=
                               dependable_shape(summary.declarations, summary)
        invalidate_summaries_for(summary.uri, previous_declarations, summary.declarations,
                                 declarations_changed || generated_shape(previous_summary) != generated_shape(summary))
        @generated_method_index.replace_file(uri: summary.uri, facts: summary.generated_method_facts)
        mark_reference_index_dirty
        true
      end

      note_dependents_need_analysis(summary.uri) if applied && declarations_changed && queue_dependents
      applied
    end

    # **The index knew, and nothing asked it to say so** (`024.344`).
    # Changing a method's arity in one open file left the caller in
    # another open file showing its old diagnostics: this method's
    # invalidation is real -- a forced re-analysis produces
    # `takes 2 arguments, but 1 given` immediately -- and nothing was
    # asking for one, so the warning waited for the caller's own next
    # edit, and a warning that had gone away waited the same way.
    #
    # **Through the settled queue, not straight to `#publish_diagnostics`.**
    # That queue exists because analysis is expensive and drains when the
    # input is quiet, so a burst of keystrokes costs one pass rather than
    # one per stroke. Every open document, because what changed here may
    # be reached from any of them; a *precise* dependency set is worth
    # having and is not what this is -- `docs/reviews/2026-09-05-critical-review.md`
    # (R05) says to start with the open documents and add precision from
    # measurement, and that is what this is.
    #
    # **Only when the declarations changed.** Re-indexing a file whose
    # method set came out the same says nothing about anyone else, and
    # queueing on every re-index would put every open file through the
    # engine on every settle.
    def note_dependents_need_analysis(changed_uri)
      @document_store.open_documents.each do |document|
        next if document.uri == changed_uri

        note_analysis_needed(document.uri)
      end
    end

    # **What another file can depend on**, which is more than the name.
    # The first version of this compared names and kinds, and the arity
    # change the review reproduces -- `def take(x)` to `def take(x, y)` --
    # leaves both identical, so the caller was still not refreshed. The
    # parameter list and the visibility are the rest of what a call site
    # is judged against.
    #
    # A *moved* method is the same declaration to a caller, and a body
    # edit changes nothing here, which is what keeps a keystroke from
    # queueing every open file.
    def declaration_set(declarations)
      declarations.map do |declaration|
        [declaration.symbol_id.kind, declaration.symbol_id.owner, declaration.symbol_id.name,
         declaration.visibility,
         Array(declaration.parameters).map { |parameter| [parameter.name, parameter.kind] }]
      end.to_set
    end

    # **The declarations are not the whole of what another file depends
    # on.** A superclass changed, an `include` removed or an
    # `alias_method` deleted alters what a caller may call while every
    # declaration in the file stays identical -- and a cold review
    # measured all three leaving the caller stale. They are cheap to
    # compare and they change rarely, which is the opposite of a body.
    #
    # **A body is deliberately left out.** A `def make = Helper.new`
    # becoming `Other.new` changes the caller's inferred receiver type and
    # is not caught here; including body text would queue every open file
    # on every keystroke inside any method, which is the cost `024.344`'s
    # own regression was about. Recorded in intake rather than traded for
    # that.
    # A `nil` summary is a file this Server has not held one for, and its
    # ancestor and alias sets are *empty*, not unknown -- read as `nil`
    # they differed from every real summary's empty set, so the first
    # index of any file (a watched `.txt` included) read as a change and
    # queued every open document. R2's own shape, one layer down.
    def dependable_shape(declarations, summary)
      [declaration_set(declarations),
       (summary&.ancestor_facts || []).map { |fact| [fact.owner, fact.relation, fact.target] }.to_set,
       (summary&.alias_facts || []).map { |fact| [fact.owner, fact.new_name, fact.old_name, fact.singleton] }.to_set,
       (summary&.open_surface_owners || []).to_set]
    end

    # "ColdIndexer did not visit it" is not the same fact as "it was
    # deleted", and treating them as one silently dropped live files out
    # of the index. ColdIndexer only walks its own include/exclude
    # filters (DEFAULT_EXCLUDED_DIRS covers vendor/tmp/log/storage/...),
    # while `reindex_from_disk` indexes whatever the client's watcher
    # reports -- and that glob has no such exclusions. Anything indexed
    # through the wider path but skipped by the narrower one was
    # therefore purged on the next re-index, reappeared when touched, and
    # was purged again: permanently flapping. The symlink-dedup
    # early-return in ColdIndexer never records a `seen` URI either, so
    # it hit the same hole.
    #
    # Absence is now *verified* rather than inferred, which is correct no
    # matter how the two path sets diverge in future. Also one critical
    # section instead of one per URI, so a concurrent request can never
    # observe a half-swept index.
    # Claims the newest generation for a whole-section refresh. The
    # caller compares it again after acquiring @agent_refresh_mutex and
    # bows out if a newer request has since arrived.
    def claim_refresh_generation(kind)
      @refresh_state_mutex.synchronize { @refresh_generations[kind] += 1 }
    end

    def refresh_generation_current?(kind, generation)
      @refresh_state_mutex.synchronize { @refresh_generations[kind] == generation }
    end

    def enqueue_model_names(names)
      @refresh_state_mutex.synchronize { @pending_model_names |= names.to_a }
    end

    def drain_model_names
      @refresh_state_mutex.synchronize { @pending_model_names.tap { @pending_model_names = [] } }
    end

    # At most one thread may *wait* for the model-refresh mutex. Every
    # queued thread would refresh exactly the same thing -- whoever gets
    # the mutex drains the whole pending set -- so the ones behind the
    # first waiter are pure accumulation.
    #
    # The slot is released the moment its holder acquires the mutex and
    # before it drains, which is what makes bowing out safe: a thread that
    # finds the slot taken knows the waiter has not drained yet, so the
    # names it just enqueued are still ahead of that waiter's drain. A
    # dead waiter (killed during shutdown) never wedges the queue, since
    # liveness is rechecked on every claim.
    def claim_model_refresh_slot
      @refresh_state_mutex.synchronize do
        next false if @model_refresh_waiter&.alive?

        @model_refresh_waiter = Thread.current
        true
      end
    end

    def release_model_refresh_slot
      @refresh_state_mutex.synchronize do
        @model_refresh_waiter = nil if @model_refresh_waiter == Thread.current
      end
    end

    def sweep_deleted_cold_files(existing_disk_uris, seen_uris)
      deleted = (existing_disk_uris - seen_uris.to_a).reject do |uri|
        path = UriUtil.to_path(uri)
        # A URI whose path cannot be derived is *unverifiable*, not
        # verified-absent -- keeping it is the direction that matches
        # this method's whole point. Treating nil as "gone" would have
        # reintroduced exactly the inference this check replaced.
        path.nil? || File.file?(path)
      end
      return if deleted.empty?

      @index_mutation_mutex.synchronize do
        deleted.each do |uri|
          next unless @workspace_index.summary_for_uri(uri)&.source == :disk

          remove_index_contribution(uri)
        end
      end
    end

    def remove_index_contribution(uri)
      @workspace_index.remove_file(uri)
      @hierarchy_index.remove_file(uri)
      @reference_index.remove_file(uri)
      @generated_method_index.remove_file(uri)
      @file_summaries.delete(uri)
      @method_summary_store.clear_workspace
      mark_reference_index_dirty
    end

    def cache_root
      xdg = ENV["XDG_CACHE_HOME"]
      File.join(xdg.nil? || xdg.empty? ? File.join(Dir.home, ".cache") : xdg, "ovallsp")
    end

    # Task 021: one persistent, on-disk FileSummary cache per distinct
    # (schema, Ruby, Prism, workspace, Gemfile.lock, RBS, settings)
    # combination -- see Cache::Key's own docs for why folding all of
    # that into one directory name is enough to make every one of those
    # dimensions "just work" as an invalidation trigger, with no
    # migration code needed. A user-level cache root (not inside the
    # workspace itself) survives a workspace being deleted and
    # recreated, and never needs its own .gitignore entry.
    def build_cache_store
      digest = Cache::Key.workspace_digest(
        workspace_root: @workspace_root, gemfile_lock_digest: gemfile_lock_digest, rbs_digest: rbs_digest,
        settings_digest: nil
      )
      # `<root>/<workspace>/<generation>`: pruning has to be able to tell
      # this project's abandoned generations from *another project's live
      # cache*, and a flat root cannot -- every workspace was a sibling of
      # every generation, so opening a ninth project evicted one of the
      # other eight.
      scope_dir = File.join(cache_root, Cache::Key.workspace_scope(workspace_root: @workspace_root))
      cache_dir = File.join(scope_dir, digest)
      # The marker before the generation, not after. `.prune_workspaces`
      # removes any child of the cache root that has no marker -- a
      # pre-0.2.1 flat generation, which cannot be read again -- and
      # `Store.new` creates the scope directory on its way to the
      # generation. Marking second leaves a window in which the scope
      # exists and the marker does not, and a second window's sweep
      # landing inside it deletes this window's entire scope, after which
      # this process writes cache entries into a removed directory and
      # every `save` silently rescues.
      #
      # It was a narrow window while the sweep ran on the `initialize`
      # dispatch. Moving it to a background thread below lets it overlap
      # another window's cold index, so the reorder narrows it and
      # `Cache::Store::UNMARKED_SCOPE_GRACE` is what closes it.
      Cache::Store.mark_workspace(scope_dir, Cache::Key.canonical_root(@workspace_root))
      store = Cache::Store.new(cache_dir: cache_dir)
      # After the directory exists, so the current generation is never the
      # one swept. A generation is only minted when the key changes -- a
      # Ruby upgrade, a `bundle install`, a release -- so there is
      # normally nothing to sweep after the first start. `Re-index
      # Workspace` reaches this again and starts another sweep; harmless,
      # since removing what is already removed is a no-op and the thread
      # is tracked either way.
      #
      # On a background thread, because this runs on the `initialize`
      # dispatch and every request the editor sends afterwards queues
      # behind it. 0.9 s to remove 1,000 abandoned directories, measured
      # -- and the machine this sweep exists for had 28,643 of them and
      # 2.8 GB -- around 26 seconds of a server that answers nothing. The
      # first launch after an upgrade is exactly when that bill comes
      # due, because putting the build's version in the key is what
      # abandoned them (024.51).
      #
      # Nothing waits on it for an *answer*: the current generation's
      # directory already exists, and removing *other* directories cannot
      # change what this one reads. It is tracked, though, so shutdown
      # joins it for up to the background budget and may kill it
      # mid-`remove_entry`, leaving a directory partly removed -- which
      # the next sweep finishes, because a partial directory is still an
      # abandoned one. Untracked would leak the thread instead -- which is
      # the leak `BackgroundTasks`' own header was written about.
      #
      # Rescued separately from the store. Failing to *start* the sweep is
      # a housekeeping failure and costs nothing this session; letting it
      # reach the method's own rescue would return a disabled cache and
      # make every file cold, which is a far worse answer to a
      # `ThreadError` than skipping a cleanup.
      begin
        @background_tasks.track_thread(
          Thread.new { Cache::Store.prune_generations(cache_root: cache_root, current: cache_dir) }
        )
      rescue StandardError => e
        @logger.error("failed to start the cache sweep; leaving abandoned generations in place: #{e.class}: #{e.message}")
      end
      store
    rescue StandardError => e
      @logger.error("failed to initialize persistent cache; continuing without one: #{e.class}: #{e.message}")
      Cache::Store.new(cache_dir: nil)
    end

    def gemfile_lock_digest
      path = File.join(@workspace_root, "Gemfile.lock")
      return nil unless File.file?(path)

      Digest::SHA256.file(path).hexdigest
    rescue StandardError
      nil
    end

    # No real RBS content-hash source is exposed by Signatures::Environment
    # itself (its own #generation is a load-order counter, not stable
    # across process restarts, so it can't be used as a cache-key
    # component) -- approximated from the mtime+size of every file that
    # could actually change what gets loaded (`sig/**/*.rbs` and project
    # RBI files), cheap enough to compute on every
    # startup without itself becoming a performance problem.
    def rbs_digest
      candidates = [
        File.join(@workspace_root, "sig", "**", "*.{rbs,rbi}"),
        File.join(@workspace_root, "sorbet", "rbi", "**", "*.rbi")
      ].flat_map { |pattern| Dir.glob(pattern) }
      # The collection lockfile decides *which* gem RBS get loaded, so a
      # `rbs collection update` changes every gem signature while nothing
      # under sig/ or sorbet/rbi/ moves. Without it in the fingerprint the
      # cache key is unchanged and the summaries built against the
      # previous signature set stay in use. It also has to count on its
      # own: a project can have a lockfile and no sig/ directory at all,
      # which otherwise fingerprints as "no signatures".
      lockfile = File.join(@workspace_root, Library::SignatureCollection::LOCKFILE)
      candidates << lockfile if File.file?(lockfile)
      candidates = candidates.uniq.sort
      return nil if candidates.empty?

      fingerprint = candidates.map { |f| "#{f}:#{File.mtime(f).to_i}:#{File.size(f)}" }.join("|")
      Digest::SHA256.hexdigest(fingerprint)
    rescue StandardError
      nil
    end

    # Best-effort: an RBS/Gem load failure must never block server startup
    # (docs/design/tasks/012-rbs-rbi-and-external-signatures.md "RBS/RBIロード
    # 失敗でRuby source解析を停止しない") — every downstream consumer already
    # treats a nil/empty Signatures::Environment as "no signature results",
    # never as an error.
    def load_signatures_environment = load_signatures_into(Signatures::Environment.new)

    # One place that knows what a failed load does, because the two
    # callers must not differ about it: a first load and an adoption
    # of the editor's root both leave the environment readable and
    # empty rather than raising.
    def load_signatures_into(env)
      env.load(workspace_root: @workspace_root, bundle_context: @gem_signature_paths)
      env
    rescue StandardError => e
      @logger.error("failed to load RBS signatures: #{e.class}: #{e.message}")
      env
    end

    # **Reloading the environment and invalidating what read it are one
    # act, and they were written twice.** `Environment#load` mutates in
    # place, so nothing is assigned and neither index notices; the
    # watched-files path knew that and cleared both the method summaries
    # and the ancestor memo, and `#adopt_client_workspace_root` -- the
    # other in-place reload -- cleared neither. That is `024.173`'s shape:
    # one reader taught, its sibling not, and it is how the ancestor memo
    # came to survive a signature reload in the first place.
    #
    # Through a conforming client the adoption site could not produce a
    # wrong answer -- at `initialize` the memo and the gem index are both
    # empty, and `gem_index=` clears when the Agent's index arrives -- so
    # this is a census gap closed rather than a defect measured. Found by
    # cold review. The caller holds `@index_mutation_mutex` where it has
    # one; the adoption runs before any other thread exists.
    #
    # **No mutation names the adoption site, and that is the point.** No
    # example can fail on it, because no answer it could spoil exists yet
    # at that moment -- so a pin there would be a claim this method cannot
    # make. What is pinned is `#signatures_reloaded` itself, through the
    # watched-files reload, which reaches it by this same method. The
    # value here is that there is one of these rather than two.
    def reload_signatures
      load_signatures_into(@signatures)
      @method_summary_store.clear
      # The signature environment is the third input to an ancestor
      # chain, through `#canonical_name`'s `declares?` -- and the only
      # one that changes without either index being written to.
      @hierarchy_index.signatures_reloaded
    end

    # Starts the Runtime Agent on a background thread — never the request
    # thread, so a slow or absent Rails boot can't delay any LSP response
    # (docs/02-architecture.md section 8's threading model) — but only
    # once the *client* has explicitly said the workspace is trusted.
    # Workspace Trust is a VS Code (client-side) concept with no standard
    # LSP field for it, so the client passes it through
    # `initializationOptions.workspaceTrusted` (see vscode/src/extension.ts).
    # Fail-closed by design: anything other than a literal `true` — absent,
    # `false`, or a client that doesn't send `initializationOptions` at all
    # — skips starting the Agent, per docs/02-architecture.md section 11
    # ("Workspace Trustがない場合...起動しない") and
    # docs/10-ai-execution-guide.md section 8 ("Workspace Trustを迂回して
    # code executionしていないか"). The VS Code extension always sends this
    # explicitly, so real usage is unaffected; a client that never mentions
    # trust at all gets static-only behavior rather than an implicit grant.
    # Takes no argument: the trust it needs is the value recorded at
    # `initialize`, not something a caller supplies. It used to take the
    # params and inspect them, which let a caller believe passing
    # `workspaceTrusted: true` was what granted permission.
    def maybe_start_agent
      unless trusted_for_execution?("starting the Runtime Agent")
        return
      end

      @agent_bootstrap_pending = true

      bootstrap = @agent_bootstrap
      root = @workspace_root
      logger = @logger
      route_registry = @route_registry
      model_registry = @model_registry
      mutex = @agent_restart_mutex
      background_tasks = @background_tasks

      thread = Thread.new do
        # Serialized on the same mutex #restart_agent uses: an extremely
        # fast client could in principle fire a file-change restart before
        # this initial bootstrap finishes, and without sharing the lock,
        # both writes to @agent_manager could interleave the same way
        # described in #restart_agent's comment.
        mutex.synchronize do
          manager = start_agent_bootstrap(
            bootstrap,
            root: root, logger: logger, route_registry: route_registry, model_registry: model_registry,
            on_unavailable: method(:handle_agent_unavailable),
            # Registers the manager with BackgroundTasks the moment it
            # exists -- before `bootstrap.start`'s own blocking hello
            # handshake even begins -- so Server#shutdown_background_tasks
            # can reach and cancel it even if this whole method call never
            # returns (a real Rails boot can take tens of seconds; an
            # unresponsive one takes up to hello_timeout). Deliberately
            # does NOT assign @agent_manager here (found by an independent
            # review): doing so made #status_result/#with_ready_agent see
            # a non-nil, not-yet-ready manager for the entire boot and
            # report "agent-unavailable" (defined elsewhere as "attempted
            # but not currently responding") for what's actually just
            # normal, in-progress startup. @agent_manager is only ever
            # assigned its final value below, once #start has actually
            # returned -- exactly the pre-this-fix timing. BackgroundTasks
            # tracks (and can cancel) the manager independently of
            # whatever Server's own @agent_manager ivar currently holds.
            on_manager_created: ->(created) { background_tasks.track_manager(created) }
          )
          # Coerced *before* tracking (not after): #coerce_agent_manager is
          # the one place a return-value-contract violation gets caught,
          # and tracking a value that failed that check (an Integer, say)
          # would just pollute BackgroundTasks' registry with something
          # #shutdown's own `manager.stop` call has to rescue around,
          # never usefully call. #track_manager is idempotent by identity,
          # so re-tracking the same (valid) manager here is a harmless
          # no-op when the bootstrap already called on_manager_created
          # above -- and is the only registration at all for a bootstrap
          # (real or test double) that doesn't call that hook, closing the
          # gap where such a manager would never be reachable from
          # #shutdown_background_tasks (found by an independent review).
          @agent_manager = background_tasks.track_manager(coerce_agent_manager(manager))
        end
        if agent_manager_ready?(@agent_manager)
          @agent_supervisor.record_success
          cancel_scheduled_agent_retries
          # Only now is there an Agent to ask. The snapshot's own republish
          # already ran, from inside the bootstrap call above, while
          # @agent_manager was still unassigned -- so the unknown-method
          # check saw no Agent, did not defer, and reported the very false
          # positives this release removes. Everything open is answered
          # once more, with the Agent in place.
          #
          # This is the ordinary path, not a race: VS Code restores its
          # editors at startup and opens them immediately, while a real
          # Rails boot takes tens of seconds.
          republish_open_diagnostics
        end
      rescue StandardError => e
        logger.error("Runtime Agent bootstrap failed: #{e.class}: #{e.message}")
      ensure
        # Settled, ready or not: a bootstrap that never reaches :ready
        # degrades to static-only with no retry, so this is the only
        # point at which the workspace's answers stop changing.
        @agent_bootstrap_pending = false
        begin
          start_workspace_diagnostics
        rescue StandardError => e
          logger.error("failed to start the workspace pass: #{e.class}: #{e.message}")
        end
      end
      background_tasks.track_thread(thread)
    end

    # Task 022: called (on whichever thread AgentProcessManager's own
    # reader thread or a timed-out request runs on) exactly once each
    # time an Agent that had been :ready unexpectedly becomes
    # unavailable -- never for an explicit #stop, and never for a
    # bootstrap that never reached :ready in the first place (that
    # degrades straight to static-only with no automatic retry, matching
    # the pre-Task-022 behavior for "the Agent never worked" as opposed
    # to "the Agent was working and then crashed").
    def handle_agent_unavailable(reason)
      delay = @agent_supervisor.record_failure_and_next_delay
      if delay.nil?
        @logger.error(
          "runtime agent crash-looped (#{reason}); giving up automatic restarts -- use " \
          "'OvalLSP: Restart Rails Agent' to try again manually"
        )
        # No answer is ever coming now, so the unknown-method check must
        # stop waiting for one. It defers on a receiver only an Agent could
        # judge, which is right while one exists and disables the check
        # outright once none does -- and a crash-looped Agent looks exactly
        # like no Agent to the user. Answers already given are kept: they
        # were true about the application that was running.
        @ancestry_registry.deactivate!
        return
      end

      @logger.warn("runtime agent became unavailable (#{reason}); retrying in #{delay}s")
      retry_generation = @agent_retry_mutex.synchronize do
        @agent_retry_generation += 1
      end
      # Tracked so shutdown can reclaim it -- it owns no subprocess of its
      # own (unlike the bootstrap/restart threads), so BackgroundTasks#shutdown
      # killing it outright once its bounded join expires is safe: no
      # scheduled restart ever fires after Server#run has already exited.
      @background_tasks.track_thread(Thread.new do
        sleep delay
        next unless scheduled_agent_retry_current?(retry_generation)

        restart_agent(retry_generation: retry_generation)
      end)
    end

    def cancel_scheduled_agent_retries
      @agent_retry_mutex.synchronize { @agent_retry_generation += 1 }
    end

    def scheduled_agent_retry_current?(generation)
      @agent_retry_mutex.synchronize { @agent_retry_generation == generation }
    end

    def workspace_trusted?(params)
      options = params && params[:initializationOptions]
      options.is_a?(Hash) && options[:workspaceTrusted] == true
    end

    # The one place that decides whether this server may execute the
    # workspace's code, so that a new entry point cannot be added without
    # meeting it. Fail-closed: `@workspace_trusted` is nil before
    # `initialize` has been handled at all, and nil is not true.
    #
    # Named for what it protects rather than for the flag it reads --
    # `maybe_start_agent`'s own comment already explains why anything but
    # a literal `true` is a refusal.
    def trusted_for_execution?(what)
      return true if @workspace_trusted

      @logger.warn("workspace trust not confirmed; not #{what}")
      false
    end

    def document_symbol_result(params)
      summary = @file_summaries[params.fetch(:textDocument).fetch(:uri)]
      return [] unless summary

      Index::DocumentSymbolBuilder.build(summary.declarations)
    end

    # Custom (non-LSP-standard) request: infers the type of the expression
    # at a position using local-only inference (docs/design/tasks/004-type-model-and-local-inference.md).
    # For a .erb view (Task 008), the query runs against the Ruby
    # extracted from the template's <% %> regions -- #analyzable_document,
    # the same document the other eight position handlers get -- seeded
    # with the conventionally-corresponding controller action's instance
    # variable types.
    def explain_type_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      return { type: Types::UNKNOWN.to_s } unless document

      position = params.fetch(:position)
      query_context = build_query_context(uri, position)
      type = @query_service.type_at(document, position, initial_env: view_initial_env(uri), budget: query_context.budget)
      warn_if_stale(query_context)
      { type: type.to_s }
    end

    def erb_view?(uri)
      uri.end_with?(".erb")
    end

    # The document every position-based query should look at.
    #
    # For an .erb file that is the *extracted* Ruby, not the template:
    # asking the type engine about a position in raw HTML gets whatever
    # Prism made of the markup, which is how a partial's local was read as
    # a String and completion inside a template returned nothing at all.
    # ParserService already extracts before parsing, so every other
    # consumer has to agree with it or the two disagree about what the
    # file contains.
    #
    # Extraction blanks non-Ruby regions in place, preserving every line
    # and column, so a position needs no remapping and neither does a
    # range in the answer.
    #
    # Applied once, where documents are fetched, rather than at each of
    # the handlers that take a position -- which is what let completion,
    # signature help, definition, references and rename be wrong before
    # 0.2.1, and what let hover and explainType be wrong until `024.240`.
    #
    # Every position handler now fetches through here. `explainType`
    # built a *second* extracted document of its own -- the same
    # construction, so its answers never moved -- while `hover` passed
    # the raw buffer down to `#hover_lines`, which is where the position
    # landed in ERB text and why the `!erb_view?` compensation lived
    # there and nowhere else. The
    # difference was not visible from either site: hover's answer came
    # out of one document and its receiver lookup out of the other, so
    # `#hover_lines` switched the receiver lookup off for `.erb`
    # altogether and a template's hover answered nothing where
    # completion and go to definition, at the same character, answered.
    def analyzable_document(document)
      return document unless document && erb_view?(document.uri)

      TextDocument.new(
        uri: document.uri, text: Erb::RubyRegionExtractor.extract_ruby_source(document.text),
        version: document.version, language_id: "ruby"
      )
    end

    # The instance variables a position in this document starts out
    # knowing: for a template, the ones its controller action assigned --
    # nothing in the template itself assigns them -- and for a .rb buffer,
    # none, because the buffer assigns its own.
    #
    # One spelling, read by both the type query and
    # #receiver_type_before_dot, because there were two and they drifted:
    # one seeded a document it extracted itself, the other seeded the
    # document #analyzable_document had already extracted. Callers pass
    # the uri rather than the document so that this cannot be asked about
    # a document whose extraction state differs from the one being
    # queried.
    def view_initial_env(uri)
      return {} unless erb_view?(uri)

      partial_locals.environment_of(uri) || ivars_for_view(uri)
    end

    # What of that a report may rest on: a view another controller draws
    # too is given whatever that one assigns.
    def certainly_given(uri)
      return {} unless erb_view?(uri)

      partial_locals.certain_of(uri) || controller_ivars.sole_ivars_for_view(uri) { |view, controller| partial_locals.drawn_elsewhere?(view, controller) }
    end

    def partial_locals
      @partial_locals ||= Views::PartialLocals.new(
        workspace_index: @workspace_index, local_inferencer: @local_inferencer, environment: method(:view_initial_env),
        read: lambda do |uri, raw: false|
          document = @document_store.fetch(uri: uri) || load_document_from_disk(uri)
          raw ? document : analyzable_document(document)
        end
      )
    end

    # Task 013's QueryContext, actually constructed and consulted (a
    # follow-up review of Tasks 009-013 found it defined to match the
    # design doc's interface but never instantiated anywhere) — captures
    # each generation-bearing index's state *before* a query runs, so
    # #warn_if_stale can tell afterward whether a concurrent background
    # thread (ColdIndexer, the Runtime Agent) mutated it mid-computation.
    # `budget` stays nil (LocalInferencer's own default) for now; the
    # field exists so a future caller with an actual timeout need can set
    # it per-request without changing this plumbing.
    def build_query_context(uri, position)
      Semantic::QueryContext.new(
        uri: uri, position: position,
        workspace_generation: @workspace_index.generation, signature_generation: @signatures.generation
      )
    end

    # Only logged, not surfaced to the client -- LSP's hover/explainType
    # responses have no standard "this result may be stale" field, and a
    # result computed from an index that changed mid-query is still very
    # likely useful (usually, the change was unrelated to what was being
    # queried). This is observability, not a correctness guarantee.
    def warn_if_stale(query_context)
      return unless query_context.stale?(workspace_generation: @workspace_index.generation,
                                          signature_generation: @signatures.generation)

      @logger.warn("query for #{query_context.uri} at #{query_context.position} became stale mid-computation")
    end

    # View inference lives in `Views::ControllerIvars`, not here. It was
    # 395 lines that never touched the protocol, which is what this class
    # is for (`024.63`, `048`).
    def assigned_ivars_for(uri, view_document = nil)
      controller_ivars.assigned_ivars_for(uri, view_document) { |view, controller| partial_locals.drawn_elsewhere?(view, controller) }
    end

    def ivars_for_view(view_uri)
      controller_ivars.ivars_for_view(view_uri)
    end

    def controller_ivars
      @controller_ivars ||= Views::ControllerIvars.new(
        document_store: @document_store, workspace_index: @workspace_index,
        hierarchy_index: @hierarchy_index, local_inferencer: @local_inferencer,
        parser_service: @parser_service, logger: @logger, file_summaries: @file_summaries
      )
    end

    # Not view inference: hover documentation and the cold index read it
    # too, so it stays reachable from here (`048`).
    def load_document_from_disk(uri)
      DocumentFromDisk.load(uri, logger: @logger)
    end

    # Lexical-only "go to definition": resolves the identifier under the
    # cursor by name against the workspace index (docs/03-semantic-engine.md
    # section 6's name-heuristic fallback) and, if it's a route helper,
    # against the route registry too. Real reference tracking arrives with
    # the type engine.
    def definition_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      return [] unless document

      position = params.fetch(:position)
      found = syntactic_definitions(document, position)
      return found if found

      word = word_at_position(document, position)
      return [] unless word

      # A receiver-qualified call (Task 013) resolves through the type
      # engine first — it's a real answer, not a name-heuristic guess —
      # falling through to the lexical/route-helper heuristics either
      # when there's no receiver at all (a bare class/constant reference)
      # or the type engine found nothing for it.
      receiver_type = receiver_type_before_dot(document, position)
      typed = receiver_type ? @query_service.definitions_of(receiver_type, word) : []
      return typed unless typed.empty?

      on_self = receiverless_definitions(document, position, word)
      return on_self unless on_self.empty?

      # The cursor on a declaration's own name answers with that
      # declaration. Jumping there is a no-op, which is the point:
      # answering nothing makes the editor say "No definition found",
      # which reads as a failure rather than as "you are already there".
      # 0.2.1 lost this by tightening the receiverless path, and recorded
      # nothing about it.
      here = declaration_at_cursor(document, position)
      return here unless here.empty?

      lexical = @workspace_index.find_by_simple_name(word).map { |match| { uri: match[:uri], range: match[:range] } }
      found = (lexical + route_helper_definitions(word)).uniq
      found.empty? && receiver_dot_before?(document, position) ? same_named_methods(document, position, word) : found
    end

    MAX_SAME_NAMED = 20

    # Where nothing says what the receiver is, every method it could be, for
    # the reader to pick from. A receiver that is known and has no such
    # method is given nothing.
    def same_named_methods(document, position, word)
      return [] if receiver_known?(document, position)

      found = @workspace_index.instance_methods_named(word)
      own = found.reject { |entry| @workspace_index.library?(entry[:uri]) }
      found = own unless own.empty?
      found.length > MAX_SAME_NAMED ? [] : found
    end

    # What the syntax tree says the cursor is on: a variable, a constant,
    # `super`, a symbol or a file name, and any call whose receiver has a
    # type.
    def syntactic_definitions(document, position)
      Features::Definition.new(
        document: document,
        analysis: @local_inferencer.analysis_of(document, view_initial_env(document.uri)),
        context: @analysis.semantic_context(route_registry: @route_registry),
        query_service: @query_service, files: source_files,
        variables: ->(owner, singleton, name) { variable_assignments(document, owner, singleton, name) }
      ).locations(position)
    rescue StandardError => e
      @logger.error("failed to find a definition in #{document.uri}: #{e.class}: #{e.message}")
      nil
    end

    def source_files = Features::SourceFiles.new(root: @workspace_root, gem_paths: @library.gem_paths)

    # Where the class assigns the variable: this file first, then the rest
    # of the class and what it inherits. A view reads its controller's.
    def variable_assignments(document, owner, singleton, name)
      if erb_view?(document.uri)
        owners, summaries = controller_ivars.assigning_classes(document.uri)
        singleton = nil
      else
        owners = owner ? @hierarchy_index.ancestors(owner).filter_map(&:name_or_nil) : []
        summaries = [@file_summaries[document.uri]].compact
      end
      owners = owners.map { |found| Index::SymbolId.qualify_owner(found) } << owner
      found = assignments_in(summaries, owners, singleton, name)
      return found unless found.empty? && !erb_view?(document.uri)

      assignments_in(@file_summaries.values, owners, singleton, name)
    end

    # The variables that what a class is built from assigns, in whichever
    # files.
    def inherited_variables(document, position)
      return [] if erb_view?(document.uri)

      root = @local_inferencer.analysis_of(document, {}).root
      path = Features::SyntaxPath.new(root, document.position_to_byte_offset(position))
      owner = path.nesting.first or return []

      owners = @hierarchy_index.ancestors(owner).filter_map(&:name_or_nil).map { |name| Index::SymbolId.qualify_owner(name) }
      @file_summaries.each_value.flat_map(&:reference_candidates).filter_map do |found|
        next unless %i[ivar cvar].include?(found.kind) && found.write && owners.include?(found.owner)

        found.name if found.kind == :cvar || found.singleton == path.singleton?
      end.uniq
    end

    def assignments_in(summaries, owners, singleton, name)
      summaries.flat_map do |summary|
        summary.reference_candidates.filter_map do |candidate|
          next unless candidate.name == name && candidate.write && owners.include?(candidate.owner)
          next unless candidate.kind == :cvar || singleton.nil? || candidate.singleton == singleton

          { uri: summary.uri, range: candidate.location }
        end
      end
    end

    # A call with no receiver is a call on the enclosing `self`, and that
    # is the *only* way most Ruby calls a method of its own class.
    #
    # Without this the fallback below is the whole answer, and it is a
    # name lookup restricted to classes, modules and constants -- so
    # `article_params` in a scaffolded Rails controller resolved to
    # nothing, while find-references on the same pair answered two.
    # `EXTENSION_CAPABILITIES.md`'s D1 row promises the jump for "a call
    # to a workspace method"; its example wrote a receiver, which is why
    # the row read PASS.
    #
    # The same question `PrefixCompletion` answers for "methods callable
    # here", asked the same way -- through the type engine rather than by
    # name, so this cannot jump to an unrelated method that happens to
    # share the word.
    def declaration_at_cursor(document, position)
      summary = @file_summaries[document.uri] || @parser_service.summarize(document)
      declaration = declaration_named_at(summary, position)
      return [] unless declaration

      [{ uri: document.uri, range: declaration.location }]
    rescue StandardError
      []
    end

    def receiverless_definitions(document, position, word)
      return [] unless receiverless_call_at?(document, position)

      # `#implicit_self_type`, not `#self_type`: a bare call at the top
      # level of a file has `Object` as its receiver, and a `def helper`
      # written there is `Object`'s. `024.230`.
      self_type = @query_service.scope_at(document, position)&.implicit_self_type
      return [] unless self_type

      @query_service.definitions_of(self_type, word)
    end

    # A route helper's primary definition is its routes.rb source line (the
    # RouteRegistry.route_helper's location — absent for a route Task 006's
    # "source location unavailable" case falls back to, so it's simply
    # omitted rather than pointing somewhere meaningless). Its secondary
    # definitions are every controller action it can dispatch to, resolved
    # via the workspace index — GET actions sort first, so a plain resource
    # route's "show" action leads.
    def route_helper_definitions(word)
      helper = @route_registry.find_by_method_name(word)
      return [] unless helper

      locations = []
      if helper.source_location
        line = helper.source_location.fetch(:line)
        column = helper.source_location.fetch(:column, 0)
        locations << {
          uri: UriUtil.from_path(helper.source_location.fetch(:path)),
          range: { start: { line: line, character: column }, end: { line: line, character: column } }
        }
      end

      helper.action_targets.each do |target|
        owner = Routes::ControllerNaming.owner_name(target.controller)
        next unless owner

        symbol_id = Index::SymbolId.new(kind: :instance_method, owner: owner, name: target.action, discriminator: nil)
        @workspace_index.declarations_with_uri(symbol_id).each do |(decl_uri, decl)|
          locations << { uri: decl_uri, range: decl.location }
        end
      end

      locations
    end

    # Task 014: asks `#symbol_id_and_range_at` which symbol is under the
    # cursor -- normally the reference candidate ParserService already
    # recorded at `position` (the same candidate list
    # #find_references_named resolves into ReferenceIndex),
    # resolved again to learn its SymbolId -- then returns every location
    # ReferenceIndex has for that SymbolId. Resolving just the one clicked-on candidate
    # rather than looking up a pre-built "SymbolId at position" table
    # keeps this consistent with Hover/Definition/Completion's own "same
    # expression, same resolution path" property from Task 013 -- it's
    # the exact same #resolve a background reindex would have run.
    def references_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return [] unless document && summary

      symbol_id, = symbol_id_and_range_at(document, summary, uri, params.fetch(:position))
      return [] unless symbol_id

      symbol_ids = declared_by_one_word(symbol_id)
      found = symbol_ids.flat_map { |id| @reference_index.references(id) }.map { |r| { uri: r.uri, range: r.location } }
      # A macro's word declares and is recorded as naming the method too.
      declared = symbol_ids.flat_map { |id| declaration_places(id) }
      params.dig(:context, :includeDeclaration) ? declared | found : found.uniq - declared
    end

    # `attr_accessor :total` declares a reader and a writer by one word, and
    # a `def` under `module_function` a method of the module and of what
    # includes it, and a keyword parameter is a variable and what callers
    # write. Whoever asks about one asks about both.
    def declared_by_one_word(symbol_id)
      @rename_planner.parameter(symbol_id) | @workspace_index.declarations_with_uri(symbol_id).flat_map do |uri, declared|
        next [] unless declared.name_location

        @workspace_index.summary_for_uri(uri).declarations.select { |other| other.name_location == declared.name_location }.map(&:symbol_id)
      end | [symbol_id]
    end

    def declaration_places(symbol_id)
      @workspace_index.declarations_with_uri(symbol_id)
                      .map { |uri, found| { uri: uri, range: found.name_location || found.location } }
    end

    # `textDocument/documentHighlight` -- the occurrences of the symbol
    # under the cursor, **in this file only**.
    #
    # 0.3.0's first capability, and `045` orders it first of the four that
    # need only what already exists. The comment on
    # `#symbol_id_and_range_at` named the trap this has to avoid, and it is
    # the whole reason this is not `references_result` filtered by uri:
    # References and Rename read every file that writes the name, and **the
    # editor asks for highlights on every cursor move**. So nothing here touches the reference index, and
    # `capabilities_spec`'s third F example asserts the generation does not
    # move across five requests.
    #
    # The answer comes from the open file's own summary: the candidates it
    # already recorded, narrowed by name before anything is resolved.
    # The narrowing is by *name*, not by cost -- every surviving
    # candidate is still resolved.

    # A call hierarchy names methods. A class or a constant has no
    # callers in this protocol's sense, and answering for one would be
    # a list of mentions wearing a caller's name.
    CALLABLE_KINDS = %i[instance_method singleton_method].freeze

    def document_highlight_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return [] unless document && summary

      symbol_id, = symbol_id_and_range_at(document, summary, uri, params.fetch(:position))
      return [] unless symbol_id

      highlights = matching_candidate_highlights(document, summary, uri, symbol_id)
      # **Every declaration, not the first.** A method name is not a
      # reference candidate, so this `select` is the only source of
      # `def`-line highlights -- and with a class reopened, `find` made
      # the two carets indistinguishable and left out the `def` the user
      # was standing on.
      #
      # A declaration is `Write` -- it is where the name is introduced.
      # `Read` for a call site. Neither is guessed: one comes from
      # `declarations` and the other from `reference_candidates`.
      summary.declarations.select { |d| d.symbol_id == symbol_id }.reverse_each do |declaration|
        highlights.unshift({ range: declaration.name_location || declaration.location, kind: 3 })
      end

      highlights.uniq { |h| h[:range] }
    end

    # Narrowed by name first, resolved second.
    #
    # **Text unless the site is known to be a read, and that is a
    # decision rather than an omission.**
    # A `method_call` candidate is a call, and a call reads the method --
    # `Read`, not an inference.
    #
    # **A local was `Text` when this shipped, and is `Read`/`Write` now.**
    # The reason given then was that the parser records one
    # `local_variable` kind for assignment and read alike -- true of that
    # layer, and wrong about what was knowable: the parser has four
    # separate write visitors and was discarding the distinction at
    # `#record_local_variable`. Inlay hints needed the assignment sites,
    # so the candidate carries `write` and this reads it.
    #
    # A `constant` candidate stays `Text`: it covers a class declaration's
    # own name as well as every reference to it, and nothing here
    # distinguishes them. `write` is `nil` there, which is what the guard
    # in `#highlight_kind` reads.
    def matching_candidate_highlights(document, summary, uri, symbol_id)
      same_name = summary.reference_candidates.select { |c| candidate_may_match?(symbol_id, c) }
      return [] if same_name.empty?

      resolved = @reference_resolver.resolve(document, same_name, uri: uri,
                                                                  generation: @reference_index.generation)
      by_location = same_name.to_h { |c| [c.location, c] }
      resolved.filter_map do |r|
        next unless r && r.symbol_id == symbol_id

        { range: r.location, kind: highlight_kind(by_location[r.location]) }
      end
    end

    # **The pre-filter only has to stop being narrower than the
    # resolver**, which decides afterwards -- so where the symbol's name
    # and the candidate's spelling are two different things, both are
    # admitted.
    #
    # A constant inside its own namespace is the first case: the symbol
    # is `::Api::Widget` and the source writes `Widget`, so an exact
    # comparison matched nothing and documentHighlight dropped every
    # occurrence including the one under the caret.
    #
    # A route helper is the second: `RouteHelper#name` is the route
    # *stem*, so the symbol is named `user` and every call site is
    # spelled `user_path` or `user_url` -- the pair
    # `RouteRegistry#find_by_method_name` already reverses.
    def candidate_may_match?(symbol_id, candidate)
      name = Index::SymbolId.bare_name(symbol_id.name.to_s)
      spelling = candidate.name.to_s
      return true if spelling == name || spelling.end_with?("::#{name}")
      return true if name.end_with?("::#{spelling}")

      symbol_id.kind == :route_helper && (spelling == "#{name}_path" || spelling == "#{name}_url")
    end

    # 1 = Text, 2 = Read, 3 = Write, per the protocol.
    def highlight_kind(candidate)
      return 1 unless candidate
      return 2 if %i[method_call method_name super].include?(candidate.kind)
      return 1 if candidate.write.nil?

      candidate.write ? 3 : 2
    end

    def type_hierarchy
      @type_hierarchy ||= Features::TypeHierarchy.new(workspace_index: @workspace_index, hierarchy_index: @hierarchy_index,
                                                      signatures: @signatures)
    end

    def symbol_at(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return nil unless document && summary

      symbol_id_and_range_at(document, summary, uri, params.fetch(:position)).first
    end

    def implementation_result(params)
      symbol = symbol_at(params)
      symbol ? type_hierarchy.implementations(symbol) : []
    end

    # On a class, that class; anywhere else in one, the class it is in.
    def prepare_type_hierarchy_result(params)
      symbol = symbol_at(params)
      name = symbol&.name if Features::TypeHierarchy::ICONS.key?(symbol&.kind)
      name ||= type_named_at(params)
      item = name && type_hierarchy.item(name)
      item && [item]
    end

    def type_named_at(params)
      document = analyzable_document(@document_store.fetch(uri: params.fetch(:textDocument).fetch(:uri))) or return nil

      nesting_at(document, params.fetch(:position)).first
    end

    def on_type_formatting_result(params)
      document = @document_store.fetch(uri: params.fetch(:textDocument).fetch(:uri))
      return [] if document.nil? || erb_view?(document.uri)

      [Features::BlockEnd.edit(document.text, params.fetch(:position).fetch(:line))].compact
    end

    # A template's folds are its markup's: null leaves the editor its own.
    def folding_range_result(params)
      document = @document_store.fetch(uri: params.fetch(:textDocument).fetch(:uri))
      Features::Ranges.folds(document.text) if document && !erb_view?(document.uri)
    end

    def selection_range_result(params)
      document = analyzable_document(@document_store.fetch(uri: params.fetch(:textDocument).fetch(:uri)))
      return nil if document.nil? || erb_view?(document.uri)

      root = Prism.parse(document.text).value
      lines = document.text.lines
      params.fetch(:positions).map { |position| Features::Ranges.selection(root, document.position_to_byte_offset(position), lines) }
    end

    # `textDocument/prepareCallHierarchy` and its two follow-ups.
    #
    # 0.3.0, and `045` calls it "an incremental step on the same index":
    # incoming calls are the references the reference index already holds,
    # grouped by the method each one sits inside, which is the difference
    # between a call hierarchy and the flat list Find References gives.
    #
    # **This warms the reference index and documentHighlight does not.**
    # That is the same decision read from the other side: opening a call
    # hierarchy is a deliberate action, so paying for an O(workspace)
    # rebuild once is right, where paying it on every cursor move is not.
    def prepare_call_hierarchy_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return nil unless document && summary

      symbol_id, range = symbol_id_and_range_at(document, summary, uri, params.fetch(:position))
      return nil unless symbol_id && CALLABLE_KINDS.include?(symbol_id.kind)

      # **The declaring file, not the requesting one.** A prepare at a
      # *call site* found no declaration in this file's own summary and
      # built the item out of the call: the item then asserted that the
      # method lives here, at the call, and `outgoingCalls` -- which
      # reads the body out of `item[:uri]` -- found nothing there and
      # answered "no outgoing calls" for a method that has some.
      declaration = summary.declarations.find { |d| d.symbol_id == symbol_id }
      if declaration
        return [call_hierarchy_item(symbol_id, uri, declaration.location, declaration.name_location || range)]
      end

      elsewhere = declaration_for_symbol(symbol_id)
      return [call_hierarchy_item(symbol_id, uri, range, range)] unless elsewhere

      declaring_uri, found = elsewhere
      [call_hierarchy_item(symbol_id, declaring_uri, found.location, found.name_location || found.location)]
    end

    # Callers. The protocol wants the *calling method*, so each reference is
    # attributed to the declaration whose recorded range contains it -- a
    # `def`'s range spans its whole body, which is what makes containment the
    # right question here and the wrong one in `#declaration_named_at`.
    #
    # A reference with no enclosing method is dropped rather than attributed
    # to the file: a call written at the top level has no caller this
    # protocol can name, and inventing one is an assertion about the user's
    # code that nothing supports.
    def incoming_calls_result(params)
      symbol_id = symbol_id_from_call_hierarchy_item(params.fetch(:item))
      return [] unless symbol_id

      grouped = Hash.new { |h, k| h[k] = [] }
      declared_by_one_word(symbol_id).flat_map { |id| @reference_index.references(id) }.each do |reference|
        # **A call at file scope has no calling method**, and without this
        # `enclosing.symbol_id` below is asked of nil. `024.316` recorded
        # this line and the render's `or next` as redundant, on the
        # measurement that mutating either alone left both W5 examples
        # green. Driven, that meant neither was reached rather than either
        # being spare: they guard different things, and the file-scope case
        # now has an example.
        enclosing = enclosing_callable(reference.uri, reference.location)
        next unless enclosing

        grouped[[reference.uri, enclosing.symbol_id]] << reference.location
      end

      grouped.filter_map do |(caller_uri, caller_id), ranges|
        # **Not the same guard as the one above, and not redundant with it.**
        # `enclosing_callable` reads this same list, so within one pass the
        # declaration is there by construction -- but `@file_summaries` is
        # written under `@index_mutation_mutex` and this method does not hold
        # it, so the indexing thread can replace the summary between the
        # grouping pass and this one. What it guards is that interleaving,
        # which no single-threaded example can reach; the pin above it covers
        # the half that can.
        declaration = @file_summaries[caller_uri]&.declarations&.find { |d| d.symbol_id == caller_id } or next

        { from: call_hierarchy_item(caller_id, caller_uri, declaration.location, declaration.name_location),
          fromRanges: ranges }
      end
    end

    # Callees. Read out of the method's own body in the file it is declared
    # in -- the reference index is keyed by the symbol being referred *to*,
    # so it answers the incoming question and not this one.
    def outgoing_calls_result(params)
      item = params.fetch(:item)
      symbol_id = symbol_id_from_call_hierarchy_item(item)
      uri = item[:uri]
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return [] unless symbol_id && document && summary

      declaration = summary.declarations.find { |d| d.symbol_id == symbol_id }
      return [] unless declaration

      # **The same innermost-callable rule the incoming side uses.**
      # Plain containment credited a call written inside a nested `def`
      # to the method around it, while `#incoming_calls_result`
      # credited the same call to the nested one -- the two directions
      # contradicting each other about one call.
      inside = summary.reference_candidates.select do |candidate|
        candidate.kind == :method_call &&
          enclosing_callable(uri, candidate.location)&.symbol_id == symbol_id
      end
      hidden = hidden_calls(document, declaration, symbol_id)
      return [] if inside.empty? && hidden.empty?

      resolved = @reference_resolver.resolve(document, inside, uri: uri, generation: @reference_index.generation)
      grouped = Hash.new { |h, k| h[k] = [] }
      hidden.each { |callee_id, range| grouped[callee_id] << range }
      resolved.each do |r|
        # **A `:method_call` candidate does not only resolve to a method
        # kind.** The comment that stood here said it did, and
        # `ReferenceResolver`'s route-helper and model-registry paths
        # both make it false: a `user_path(1)` call resolved to a
        # `:route_helper`, and the hierarchy then named a callee that is
        # not a method. No fixture could tell the two behaviours apart
        # because none had a route registry loaded.
        next unless CALLABLE_KINDS.include?(r.symbol_id.kind)

        grouped[r.symbol_id] << r.location
      end

      grouped.filter_map do |callee_id, ranges|
        # **Dropped rather than pointed somewhere.** With no declaration
        # this used to hand back the *calling* file and let
        # `#call_hierarchy_item` default the range to line 0, so the
        # item offered a jump to the top of the wrong file. Section 0
        # ranks no jump above a wrong one.
        target = declaration_for_symbol(callee_id) or next

        { to: call_hierarchy_item(callee_id, target.first, target.last.location, target.last.name_location),
          fromRanges: ranges }
      end
    end

    def hidden_calls(document, declaration, symbol_id)
      analysis = @local_inferencer.analysis_of(document, view_initial_env(document.uri))
      place = declaration.name_location || declaration.location
      node = Features::SyntaxPath.new(analysis.root, document.position_to_byte_offset(place[:start])).innermost(Prism::DefNode)
      return [] unless node

      lines = document.text.lines
      Features::HiddenCalls.in(node, owner: symbol_id.owner, singleton: symbol_id.kind == :singleton_method, analysis: analysis,
                                     method_resolver: @method_resolver, hierarchy_index: @hierarchy_index)
                           .map { |callee_id, location| [callee_id, Index::SourceLocation.to_range(location, lines)] }
    end

    # The protocol hands the item back verbatim, so the symbol travels in
    # `data` rather than being re-derived from a position that may have moved
    # under the user between the prepare and the expansion.
    # `range` is required. It used to default to line 0 when a caller
    # had none, which is how a callee with no declaration came back
    # pointing at the top of the calling file; the default is gone so
    # the next caller cannot reintroduce that answer by accident.
    def call_hierarchy_item(symbol_id, uri, range, selection_range)
      { name: Index::SymbolId.bare_name(symbol_id.name.to_s),
        kind: 6,
        uri: uri,
        range: range,
        selectionRange: selection_range || range,
        data: { kind: symbol_id.kind.to_s, owner: symbol_id.owner, name: symbol_id.name } }
    end

    def symbol_id_from_call_hierarchy_item(item)
      data = item[:data] or return nil

      Index::SymbolId.new(kind: data[:kind].to_sym, owner: data[:owner], name: data[:name], discriminator: nil)
    rescue StandardError => e
      # Contained: an `item` this server did not produce cannot be turned
      # into a symbol, and `nil` makes every caller above answer the empty
      # list -- which is "no hierarchy here", not a claim about the code.
      @logger.warn("call hierarchy item could not be read: #{e.class}")
      nil
    end

    # `#range_span`, the spelling `#declaration_named_at` already uses:
    # ranking on line count alone made two `def`s written on one line
    # tie, and `#min_by` keeps the first, so a call was credited to the
    # outer method that did not make it.
    def enclosing_callable(uri, location)
      @file_summaries[uri]&.declarations&.select { |d| CALLABLE_KINDS.include?(d.symbol_id.kind) }
                          &.select { |d| range_contains?(d.location, location) }
                          &.min_by { |d| range_span(d.location) }
    end

    def declaration_for_symbol(symbol_id)
      @file_summaries.each do |uri, summary|
        found = summary.declarations.find { |d| d.symbol_id == symbol_id }
        return [uri, found] if found
      end
      nil
    end

    def range_contains?(outer, inner)
      return false unless outer && inner

      after_start = outer[:start][:line] < inner[:start][:line] ||
                    (outer[:start][:line] == inner[:start][:line] &&
                     outer[:start][:character] <= inner[:start][:character])
      before_end = inner[:end][:line] < outer[:end][:line] ||
                   (inner[:end][:line] == outer[:end][:line] &&
                    inner[:end][:character] <= outer[:end][:character])
      after_start && before_end
    end

    # `textDocument/typeDefinition` -- the class an expression evaluates to.
    #
    # 0.3.0, and `045` calls it "cheap given `explainType` already resolves
    # the type": the type comes from the same `#type_at` that answers hover,
    # and the location from the index's own class declarations.
    #
    # **The difference from `textDocument/definition` is the whole point.**
    # Go to definition on `made` lands on the assignment; go to *type*
    # definition lands on `TdWidget`. An implementation that forwarded to
    # the definition handler would answer plausibly and never be right, so
    # `capabilities_spec`'s D4 asserts both at the same caret.
    #
    # Nothing is answered where the type is not a workspace class -- an
    # unknown type, a stdlib class the workspace does not declare, a union.
    # The nearest name that looks right is a guess, and section 0 ranks a
    # wrong jump below no jump.
    def type_definition_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      return [] unless document

      position = params.fetch(:position)
      query_context = build_query_context(uri, position)
      type = @query_service.type_at(document, position, initial_env: view_initial_env(uri),
                                                        budget: query_context.budget)
      warn_if_stale(query_context)
      return [] unless type.is_a?(Types::Nominal)

      @workspace_index.class_declarations(type.name.to_s)
    end

    # `textDocument/inlayHint` -- what hover already answers, put where the
    # code is.
    #
    # 0.3.0, and `045` calls it "the inference that already exists". Two
    # kinds, both from things this server already computes:
    #
    #   `counted = 1`            ->  `: Integer` after the name
    #   `resize(10, 20)`         ->  `width:` and `height:` before each
    #
    # **Nothing is labelled where the type is not known.** A hint is written
    # into the margin of the user's code and read as the engine's answer, so
    # a guess there is worse than a blank -- section 0, applied to a surface
    # that is on screen continuously rather than asked for.
    def inlay_hint_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return [] unless document && summary

      range = params.fetch(:range)
      local_type_hints(document, summary, uri, range) + parameter_name_hints(document, summary, uri, range)
    end

    # A type after each assignment, and only where the engine has one.
    LONGEST_TYPE_HINT = 60

    def local_type_hints(document, summary, uri, range)
      writes = summary.reference_candidates.select do |candidate|
        candidate.kind == :local_variable && candidate.write && position_in?(range, candidate.location[:end])
      end

      writes.filter_map do |candidate|
        type = @query_service.type_at(document, candidate.location[:end], initial_env: view_initial_env(uri))
        label = Types.uncertain?(type) || type == Types::NIL ? "" : Types.display(type)
        next if label.empty? || label.length > LONGEST_TYPE_HINT

        { position: candidate.location[:end], label: ": #{label}",
          paddingLeft: false, paddingRight: true }
      end
    end

    # The parameter each positional argument is being passed as, read from
    # the callee's own declaration.
    #
    # **Both the declaration and the call can break the index**, and
    # this said otherwise until 0.3.0: that a call-site splat needed no
    # guard because the parser recorded `positional: 0` for it. It does
    # not. `#call_argument_shape` rejects the splat *node* and keeps the
    # arguments around it, so `take(1, *rest, 3)` records two locations,
    # and Ruby fills the parameters from the flattened list:
    #
    #   $ ruby -e '
    #   def f(a, b, c) = [a, b, c]
    #   rest = [2]
    #   p f(1, *rest, 3)
    #   '
    #   # => [1, 2, 3]
    #   # ruby 3.4.10
    #
    # `3` is passed as `c`, so labelling by index writes `b:` beside it.
    # The shape records `splat:` for exactly this, and its two other
    # readers -- the arity check and the argument-type check -- each open
    # with `next if shape[:splat]`. This was the third reader and the
    # only one that did not.
    #
    # What breaks the
    # index-to-parameter mapping is a *declaration* with a required
    # parameter after an optional one -- Ruby fills the optional last:
    #
    #   $ ruby -e '
    #   def f(a, b = 1, c) = [a, b, c]
    #   p f(1, 2)
    #   '
    #   # => [1, 1, 2]
    #   # ruby 3.4.10
    #
    # The second *argument* binds to the third *parameter*, so labelling by
    # index would write `b:` beside a value Ruby passes as `c` -- in the
    # margin, continuously, as the engine's answer. A `*rest` parameter is
    # refused for the same reason.
    #
    # Optionals are labelled where the shape is plain, because there the
    # mapping does hold and refusing them was under-answering.
    def parameter_name_hints(document, summary, uri, range)
      # **The range is tested where a hint goes, not where the call's
      # name is.** `candidate.location` is the *message* -- `resize(` --
      # so on a call written across lines, a request for the argument
      # lines returned nothing (the opener was outside it) while a
      # request for the opener's line returned hints below it, outside
      # the range the client asked for. Asking whether any argument is
      # in range is both the cheap pre-filter and the right question,
      # because an argument's own position is the only place this
      # emits.
      calls = summary.reference_candidates.select do |candidate|
        candidate.kind == :method_call && candidate.arguments &&
          candidate.arguments[:positional].to_i.positive? &&
          !candidate.arguments[:splat] && named_call?(candidate.name) &&
          Array(candidate.arguments[:positional_locations]).any? { |l| position_in?(range, l[:start]) }
      end
      return [] if calls.empty?

      # **Keyed by location, not zipped.** `ReferenceResolver#resolve`
      # is a `filter_map`, so its result is shorter than `calls`
      # whenever one call cannot be resolved -- and `calls.zip(resolved)`
      # then paired every later call with the *previous* callee's
      # parameters, rendering one method's parameter names beside
      # another method's arguments. `#matching_candidate_highlights`
      # already looks references up this way.
      resolved = @reference_resolver.resolve(document, calls, uri: uri, generation: @reference_index.generation)
      by_location = resolved.to_h { |reference| [reference.location, reference] }
      calls.flat_map do |candidate|
        callee = by_location[candidate.location]&.symbol_id
        next [] unless callee

        parameters = positionally_mappable_parameters(parameters_of(callee))
        next [] if parameters.empty?

        Array(candidate.arguments[:positional_locations]).each_with_index.filter_map do |location, i|
          parameter = parameters[i]
          # `&.name`: a destructuring parameter (`def f((a, b), tail)`)
          # is a `MultiTargetNode` and has none, and interpolating nil
          # rendered a bare `:` in the margin beside the argument.
          next unless parameter&.name
          next unless position_in?(range, location[:start])
          next if argument_spells?(document, location, parameter.name)

          { position: location[:start], label: "#{parameter.name}:", paddingLeft: false, paddingRight: true }
        end
      end
    end

    # Whether a single position falls inside a range. The inlay-hint
    # handlers ask this rather than `#range_contains?`, because what has
    # to be inside the client's range is the hint, which has no extent.
    def position_in?(range, position)
      return false unless range && position

      after_start = range[:start][:line] < position[:line] ||
                    (range[:start][:line] == position[:line] &&
                     range[:start][:character] <= position[:character])
      before_end = position[:line] < range[:end][:line] ||
                   (position[:line] == range[:end][:line] &&
                    position[:character] <= range[:end][:character])
      after_start && before_end
    end

    # Whether the callee has a name worth showing beside an argument.
    # `self + v` labelled `v` with `other:`, which is true and says
    # nothing -- an operator's operands are named by the operator. A
    # name that does not begin like an identifier is one of Ruby's
    # operator methods (`+`, `<=>`, `[]`, `==`).
    # A trailing `=` is the attribute-write shape (`ParserService#visit_call_node`
    # names it the same way), and `obj.name = "x"` rendered as
    # `obj.name = value: "x"`. The index form of the same construct,
    # `arr[0] = 1`, was already silent because `[]=` does not begin like
    # an identifier -- two spellings of one thing answered oppositely.
    def named_call?(name)
      name.to_s.match?(/\A[A-Za-z_]/) && !name.to_s.end_with?("=")
    end

    # Whether the argument already spells the parameter, in which case
    # the hint repeats the line back at the reader: `take(name)` against
    # `def take(name)` rendered `name: name`. Every other language server
    # suppresses that shape, and a hint's whole value is telling the
    # reader something the code does not already say.
    #
    # It compares the argument's own source extent and nothing more. A
    # looser rule -- the last segment of a member access, an ivar's stem
    # -- buys a few more suppressions by deciding that two different
    # expressions are the same expression, which is a claim rather than
    # a rendering choice.
    def argument_spells?(document, location, parameter_name)
      first = document.position_to_char_offset(location[:start])
      last = document.position_to_char_offset(location[:end])
      return false unless last > first

      document.text[first...last] == parameter_name.to_s
    end

    # The leading run of positional parameters, or nothing at all when the
    # list is one an index cannot address. See the session above.
    def positionally_mappable_parameters(parameters)
      positional = parameters.take_while { |parameter| %i[required optional].include?(parameter.kind) }
      return [] if positional.length < parameters.length && parameters[positional.length].kind == :rest
      return [] if positional.any? { |parameter| parameter.kind == :optional } &&
                   positional.last&.kind == :required

      positional
    end

    def parameters_of(symbol_id)
      _, found = @workspace_index.declarations_with_uri(symbol_id).first
      found ? Array(found.parameters) : []
    end

    # Diagnostic fixes plus explicit stdlib imports (Task 064, ADR-0007).
    # Imports must also be reachable without diagnostics in safe mode.
    def code_action_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return [] unless document && summary

      actions = Array(params.dig(:context, :diagnostics)).flat_map do |diagnostic|
        # Ours, or nothing. The two `find`-on-range checks below are a
        # second line of defence and were serving as the first.
        next [] unless diagnostic[:source] == DIAGNOSTIC_SOURCE

        case diagnostic[:code]
        when "unknown-method"
          similar_method_action(document, summary, uri, diagnostic) + define_method_action(document, summary, uri, diagnostic)
        when "unresolved-constant" then similar_constant_action(document, summary, uri, diagnostic)
        when "unknown-route-helper" then route_helper_action(document, summary, uri, diagnostic)
        when "argument-count" then surplus_argument_action(document, summary, uri, diagnostic)
        else []
        end
      end.compact
      actions + auto_require_actions(document, summary, params)
    end

    # `require "json"` for a constant of the standard library that no file of
    # the project requires. A Rails application has loaded most of them.
    def auto_require_actions(document, summary, params)
      return [] unless @versioned_document_edits && @cold_index_complete && !@cold_indexing
      return [] unless document.language_id == "ruby" && !erb_view?(document.uri) && document.version.is_a?(Integer)
      return [] unless summary.buffer_id == document.buffer_id && summary.document_version == document.version
      return [] unless inside_workspace?(document.uri) && !rails_workspace?

      only = params.dig(:context, :only)
      return [] if only && !only.empty? && !only.any? { |kind| ["", "quickfix"].include?(kind) }

      ranges = [params[:range]] + Array(params.dig(:context, :diagnostics)).filter_map do |diagnostic|
        diagnostic[:range] if diagnostic[:source] == DIAGNOSTIC_SOURCE && diagnostic[:code] == "unresolved-constant"
      end
      (features_needed(summary, ranges.compact) - required_features).map do |feature|
        edit = CodeActions::RequireInsertion.build(document.text, feature)
        { title: "Add require '#{feature}'", kind: "quickfix",
          edit: { documentChanges: [{ textDocument: { uri: document.uri, version: document.version },
                                     edits: [{ range: edit.fetch(:range), newText: edit.fetch(:new_text) }] }] } }
      end
    end

    def features_needed(summary, ranges)
      summary.reference_candidates.filter_map do |candidate|
        next unless candidate.kind == :constant
        next unless ranges.any? { |range| position_in?(range, candidate.location[:start]) || position_in?(candidate.location, range[:start]) }
        # A project's own class of the name may be the one that is meant.
        next unless @workspace_index.find_by_simple_name(candidate.name.delete_prefix("::").split("::").first).empty?

        CodeActions::MissingRequire.feature(candidate.name) { |gem| @library.may_require?(@workspace_root, gem) }
      end.uniq
    end

    def inside_workspace?(uri)
      path = UriUtil.to_path(uri)
      !path.nil? && File.expand_path(path).start_with?(File.join(File.expand_path(@workspace_root), ""))
    end

    def rails_workspace?
      !@agent_manager.nil? || @agent_bootstrap_pending ||
        %w[bin/rails config/environment.rb].any? { |marker| File.exist?(File.join(@workspace_root, marker)) }
    end

    # `def name; end` in the class the call was made on, which is the
    # receiver's class and not the file the call is written in.
    def define_method_action(document, summary, uri, diagnostic)
      candidate = summary.reference_candidates.find do |c|
        c.kind == :method_call && c.location == diagnostic[:range]
      end
      receiver = candidate && receiver_of(document, candidate)
      return [] unless receiver

      singleton = Types.class_object?(receiver)
      owner = singleton ? receiver.type_arg : receiver
      return [] unless owner.is_a?(Types::Nominal)

      target = @workspace_index.class_declarations(owner.name).first
      # An installed gem is not the user's to edit.
      return [] if target.nil? || INSTALLED_GEM_PATH.match?(target[:uri].to_s)

      edit = CodeActions::MethodDefinition.edit(
        TextDocument.new(uri: target[:uri], text: source_text(target[:uri]), version: 0, language_id: "ruby"),
        at: (target[:name_range] || target[:range])[:start], name: candidate.name, singleton: singleton,
        arity: candidate.arguments ? candidate.arguments[:positional].to_i : 0, public_needed: !candidate.receiver.nil?
      )
      return [] unless edit

      [{ title: "Define `#{'self.' if singleton}#{candidate.name}` in #{Index::SymbolId.bare_name(owner.name)}",
         kind: "quickfix", diagnostics: [diagnostic],
         edit: { changes: { target[:uri] => [edit] } } }]
    end

    INSTALLED_GEM_PATH = %r{/gems/[^/]+-[0-9][^/]*/}

    # The method that was most likely meant, among those the receiver has.
    def similar_method_action(document, summary, uri, diagnostic)
      candidate = summary.reference_candidates.find do |c|
        c.kind == :method_call && c.location == diagnostic[:range]
      end
      receiver = candidate && receiver_of(document, candidate)
      return [] unless receiver

      names = @query_service.members_of(receiver, prefix: "", context: { explicit_receiver: !candidate.receiver.nil? }).map(&:name)
      replacement_action(uri, diagnostic, CodeActions::Closest.to(candidate.name, names))
    end

    def similar_constant_action(document, summary, uri, diagnostic)
      candidate = summary.reference_candidates.find do |c|
        c.kind == :constant && c.location == diagnostic[:range]
      end
      return [] unless candidate && !candidate.name.include?("::")

      names = @constant_names.visible("", nesting: candidate.lexical_nesting).map(&:name)
      replacement_action(uri, diagnostic, CodeActions::Closest.to(candidate.name, names))
    end

    def replacement_action(uri, diagnostic, name)
      return [] unless name

      [{ title: "Change to `#{name}`", kind: "quickfix", diagnostics: [diagnostic],
         edit: { changes: { uri => [{ range: diagnostic[:range], newText: name }] } } }]
    end

    # The type a call is made on, `ClassOf[X]` for a constant in front of
    # it and for `self` in a class method.
    def receiver_of(document, candidate)
      analysis = @local_inferencer.analysis_of(document, view_initial_env(document.uri))
      offset = document.position_to_byte_offset(candidate.location[:start])
      call = Features::SyntaxPath.new(analysis.root, offset).innermost(Prism::CallNode)
      return nil unless call&.name.to_s == candidate.name

      receiver, = analysis.call_at(call)
      receiver.is_a?(Types::Union) ? Types.normalize_union(receiver.members - [Types::NIL]) : receiver
    end

    # The helper most likely meant: of the kind that was written, and one
    # that this call gives enough to build a path with.
    def route_helper_action(document, summary, uri, diagnostic)
      candidate = summary.reference_candidates.find do |c|
        c.kind == :method_call && c.location == diagnostic[:range]
      end
      return [] unless candidate

      kind = candidate.name[/_(?:path|url)\z/]
      given = candidate.arguments || {}
      names = @route_registry.completion_names.select do |name|
        name.end_with?(kind.to_s) &&
          (given[:splat] || given[:keywords] ||
            @route_registry.find_by_method_name(name).required_parts.length <= given[:positional].to_i)
      end
      replacement_action(uri, diagnostic, CodeActions::Closest.to(candidate.name, names))
    end

    # Too many arguments has a defined edit: delete the ones past the
    # maximum. **Too few does not**, and nothing is offered there -- there is
    # no value to write, and writing `nil` would be this engine putting a
    # guess into the user's file.
    def surplus_argument_action(document, summary, uri, diagnostic)
      candidate = summary.reference_candidates.find do |c|
        c.kind == :method_call && c.location == diagnostic[:range] && c.arguments
      end
      return [] unless candidate

      locations = Array(candidate.arguments[:positional_locations])
      keep = diagnostic_maximum(diagnostic)
      return [] unless keep && locations.length > keep

      surplus = locations[keep..]
      # `locations[keep - 1]` is `locations[-1]` when the callee takes
      # none -- the *last* argument -- so `from` equalled `to` and the
      # offered fix was an empty deletion at a point: clicking it
      # changed nothing and the diagnostic stayed. With nothing to keep,
      # the deletion starts at the first argument, leaving `none()`.
      from = keep.zero? ? locations.first[:start] : locations[keep - 1][:end]
      to = surplus.last[:end]
      return [] if crosses_a_heredoc?(document, from, to)

      [{ title: "Remove #{surplus.length} surplus argument#{'s' if surplus.length > 1}",
         kind: "quickfix", diagnostics: [diagnostic],
         edit: { changes: { uri => [{ range: { start: from, end: to }, newText: "" }] } } }]
    end

    # **A heredoc keeps its body on the lines below**, and the argument's
    # own range covers only the marker. Deleting `, <<~TXT` left
    #
    #     takes_one(1)
    #       body line
    #     TXT
    #
    # which still parses -- `body line` reads as a call and `TXT` as a
    # constant -- so the file changed meaning with nothing to say so, at
    # one click, on the surface where section 0 is sharpest.
    #
    # The question is asked of the text being *deleted* rather than of
    # the call, which is the whole of why it is this cheap: a heredoc
    # among the arguments being kept is not a problem, because its
    # marker stays where its body expects it, so `f(<<~A, 2)` is still
    # fixable.
    #
    # A `<<` inside a string literal in the deleted span refuses a fix
    # that would have been safe. That is the direction this surface
    # errs in everywhere else too.
    HEREDOC_OPENER = /<<[-~]?['"`]?[A-Za-z_]/

    # **Asking only whether the span *opens* a heredoc missed the span
    # that *closes* one.** With the marker among the arguments being
    # kept and the surplus argument written after the terminator --
    #
    #     takes_one(<<~SQL,
    #       select 1
    #     SQL
    #       2)
    #
    # -- the deleted text holds no `<<` at all, so the regex was silent,
    # the fix ate the body and the terminator, and the result did not
    # parse. So the question is whether the deletion *crosses* a
    # heredoc: it does when it reaches past the opener's own line while
    # a heredoc is still open there. A deletion that stays on the
    # opener's line -- `f(<<~A, 2)` losing `, 2` -- leaves the body
    # exactly where the marker expects it, and is still offered.
    def crosses_a_heredoc?(document, from, to)
      return true if opens_a_heredoc?(document, from, to)

      heredoc_line_spans(document).any? do |(open_line, close_line)|
        to[:line] > open_line && from[:line] <= close_line
      end
    end

    def opens_a_heredoc?(document, from, to)
      first = document.position_to_char_offset(from)
      last = document.position_to_char_offset(to)
      return false unless last > first

      document.text[first...last].match?(HEREDOC_OPENER)
    end

    # `[opener line, terminator line]` -- zero-based -- for every heredoc
    # in the file, asked of Prism rather than of a regexp, because the
    # regexp is exactly what could not see the closing side.
    # No `rescue`: `Prism.parse` reports a malformed file as errors on
    # the result rather than by raising, and the visitor below only
    # reads locations off the nodes it is handed.
    def heredoc_line_spans(document)
      spans = []
      Prism.parse(document.text).value.accept(HeredocCollector.new(spans))
      spans
    end

    class HeredocCollector < Prism::Visitor
      def initialize(spans)
        @spans = spans
        super()
      end

      def visit_string_node(node) = record(node) || super
      def visit_interpolated_string_node(node) = record(node) || super
      def visit_x_string_node(node) = record(node) || super
      def visit_interpolated_x_string_node(node) = record(node) || super

      private

      def record(node)
        return nil unless node.respond_to?(:heredoc?) && node.heredoc? && node.opening_loc && node.closing_loc

        @spans << [node.opening_loc.start_line - 1, node.closing_loc.start_line - 1]
        nil
      end
    end
    private_constant :HeredocCollector

    # The message states the arity, and the finding's evidence does not
    # survive the round trip to the client -- so it is read back from the
    # text the client hands in, which is the only thing the protocol
    # guarantees is the same on both sides.
    def diagnostic_maximum(diagnostic)
      # **The *maximum*.** `#expected_arity` writes a range whenever the
      # required count differs from the maximum -- "takes 1..2
      # arguments" -- and the pattern captured the first number it saw,
      # which is the minimum. The fix then deleted back to the required
      # count and silently discarded an optional argument the callee
      # accepts. (The old "at most" alternative was never produced, and
      # its second branch was unreachable behind the first.)
      message = diagnostic[:message].to_s
      return nil unless message =~ /takes (?:\d+\.\.)?(\d+)(?: positional)? argument/

      Regexp.last_match(1).to_i
    end

    def range_span(range)
      [range[:end][:line] - range[:start][:line], range[:end][:character] - range[:start][:character]]
    end

    # Task 016: LSP `textDocument/prepareRename` -- answers whether the
    # symbol under the cursor can be renamed at all, and what range/
    # placeholder the editor should show while the user types the new
    # name. Returning nil is the protocol's "renaming here is not valid"
    # -- what a client does with that is `docs/CLIENT_BEHAVIOUR.md`'s row
    # and not this file's, and the sentence here said it directly until
    # that row existed. Used for generated Rails methods and positions
    # with nothing renameable under the cursor.
    def prepare_rename_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return nil unless document && summary

      symbol_id, range = symbol_id_and_range_at(document, summary, uri, params.fetch(:position))
      return nil unless symbol_id

      refuse_another_name(document, symbol_id, range)
      reason = @rename_planner.symbol_refusal(symbol_id)
      raise RequestRefused, reason if reason

      result = @rename_planner.prepare(symbol_id)
      result && { range: without_colon(document, range), placeholder: result[:placeholder] }
    end

    # Task 016: LSP `textDocument/rename`. A rename that cannot be done
    # whole is answered with an error, whose message the editor shows where
    # the user is typing.
    def rename_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      summary = @file_summaries[uri]
      return nil unless document && summary

      symbol_id, range = symbol_id_and_range_at(document, summary, uri, params.fetch(:position))
      return nil unless symbol_id

      refuse_another_name(document, symbol_id, range)
      new_name = params.fetch(:newName)
      plan = @rename_planner.plan(symbol_id, new_name: new_name, generation: @workspace_index.generation)
      raise RequestRefused, plan.warnings.join(" ") unless plan.warnings.empty?
      return nil if plan.confirmed_edits.empty?

      moves = moved_files(symbol_id, new_name)
      say_what_was_left(plan)
      edits = plan.confirmed_edits.group_by { |edit| edit[:uri] }
                  .transform_values { |found| found.map { |edit| { range: edit[:range], newText: edit[:new_text] } } }
      return { changes: edits } if moves.empty?

      { documentChanges: edits.map { |place, found| { textDocument: { uri: place, version: open_version(place) }, edits: found } } +
        moves.map { |from, to| { kind: "rename", oldUri: from, newUri: to } } }
    end

    # `{ name: }` is recorded with the colon the edit has to replace.
    def without_colon(document, range)
      last = range[:end].merge(character: range[:end][:character] - 1)
      document.text[document.position_to_char_offset(last)] == ":" ? range.merge(end: last) : range
    end

    # The cursor on a call through an alias, on `super`, or on `new` is on a
    # method whose name is not written there.
    def refuse_another_name(document, symbol_id, range)
      return unless range && CALLABLE_KINDS.include?(symbol_id.kind) && range[:start][:line] == range[:end][:line]

      written = document.text[document.position_to_char_offset(range[:start])...document.position_to_char_offset(range[:end])]
      name = symbol_id.name.to_s
      return if [name, name.delete_suffix("="), "#{name.delete_suffix("=")}:"].include?(written)

      raise RequestRefused, "`#{written}` here is `#{name}`. Rename it where that name is written."
    end

    def moved_files(symbol_id, new_name)
      return [] unless @moves_files && %i[class module].include?(symbol_id.kind)

      uris = @workspace_index.declarations_with_uri(symbol_id).map(&:first)
      moves = Rename::Files.moves(uris, Index::SymbolId.bare_name(symbol_id.name), new_name)
      taken = Rename::Files.taken(moves)
      raise RequestRefused, "`#{File.basename(UriUtil.to_path(taken))}` already exists." if taken

      moves
    end

    def open_version(uri) = @document_store.fetch(uri: uri)&.version

    # The calls that may be of what was renamed and may not.
    def say_what_was_left(plan)
      places = plan.dynamic_candidates
      return if places.empty?

      listed = places.first(3).map { |place| "#{File.basename(UriUtil.to_path(place[:uri]).to_s)}:#{place[:range][:start][:line] + 1}" }
      listed << "…" if places.length > 3
      many = places.length == 1 ? "1 use" : "#{places.length} uses"
      show_message("Renamed. #{many} of the same name on something whose type is not known #{places.length == 1 ? "was" : "were"} " \
                   "left as #{places.length == 1 ? "it is" : "they are"}: #{listed.join(", ")}")
    end

    def show_message(text)
      @writer.write_message(jsonrpc: JSONRPC_VERSION, method: "window/showMessage", params: { type: 3, message: text })
    end

    # **The** reading of "the symbol under the cursor". Find References,
    # prepareRename, rename and `ovallsp/showTypeEvidence` all ask this
    # one question and all read this one answer; the range comes back
    # with it because prepareRename has to tell the client what to
    # highlight, and the callers that only want the symbol drop it.
    #
    # Until `024.241` there were three spellings of this and only this
    # one applied `#declaration_named_at`'s name-range rule. The other
    # two took a declaration's *whole* range, and a `def`'s range spans
    # its body -- so References and showTypeEvidence answered from a word
    # inside a comment, from a bare literal and from the closing `end`,
    # at the very positions prepareRename was already refusing. The
    # judgement was written down one method below and had not reached
    # them. Answering from one method is what stops them diverging again;
    # a second spelling is the defect, not the fix.
    #
    # A ReferenceCandidate is tried first because ParserService records
    # *usage* sites and those carry the tightest ranges. A declaration
    # site has no candidate of its own, so a caret on `def build` or
    # `class Widget` falls through to the declarations -- which is why
    # the fallback exists at all, and why it has to be the *name* it
    # matches on rather than the enclosing range.
    #
    # `textDocument/documentHighlight` was deferred to 0.3.0 with the
    # capability row that named it. It answers here now, through
    # `#document_highlight_result`. The caution this comment was left to
    # carry is what the shipped design settled: References and Rename
    # ask the reference index after this and documentHighlight does not,
    # because that reads every file which writes the name, and the editor
    # asks for highlights on every cursor move.
    def symbol_id_and_range_at(document, summary, uri, position)
      # In `take(name:)` it is on the variable before it is on the keyword.
      candidate = summary.reference_candidates.select { |c| position_within?(c.location, position) }
                         .partition { |c| c.kind != :keyword }.flatten.first
      if candidate
        resolved = @reference_resolver.resolve(document, [candidate], uri: uri, generation: @reference_index.generation).first
        return [resolved.symbol_id, candidate.location] if resolved
      end

      declaration = declaration_named_at(summary, position)
      return [nil, nil] unless declaration

      [declaration.symbol_id, declaration.name_location || declaration.location]
    end

    # The declaration whose *name* the cursor is on, not the innermost one
    # whose range contains it.
    #
    # A `def`'s recorded range spans its whole body, so "contains the
    # position" was true of every position inside the method -- a word in
    # a comment, the contents of a string, a bare number, the `def` and
    # the `end`. Rename read this rule from the start. References and
    # `ovallsp/showTypeEvidence` read a second, whole-range spelling
    # instead until `024.241`, so they answered at all of those
    # positions, and both are asked for deliberately, which is why a
    # wrong answer was rare enough to survive that long. Occurrence
    # highlighting is asked on every cursor move, and would have made it
    # continuous: a box on the enclosing method's name almost anywhere
    # the caret went. Every one of them reads this now, through
    # `#symbol_id_and_range_at`.
    #
    # `name_location` is the name; a declaration without one (a class
    # reopened by a dynamic form) falls back to its whole range, which for
    # those shapes is the name.
    #
    # `min_by` takes the *smallest* match rather than the first, which
    # matters for exactly those fallback shapes: a declaration standing
    # in its whole range can enclose a nested one, and `declarations`
    # lists a class before the methods inside it.
    def declaration_named_at(summary, position)
      summary.declarations
             .select { |d| position_within?(d.name_location || d.location, position) }
             .min_by { |d| range_span(d.name_location || d.location) }
    end

    def position_within?(range, position)
      start = range[:start]
      finish = range[:end]
      return false if position[:line] < start[:line] || position[:line] > finish[:line]
      return false if position[:line] == start[:line] && position[:character] < start[:character]
      return false if position[:line] == finish[:line] && position[:character] > finish[:character]

      true
    end

    # LSP CompletionItemKind values used below: Function=3, Method=2,
    # Field=5, Property=10.
    COMPLETION_KIND = { source: 2, model_column: 5, model_association: 10, signature: 2, model_api: 2 }.freeze

    # Route helper completion (Task 006) is unconditional-on-nonempty-
    # prefix, unioned with QueryService member completion (Task 013) when
    # the cursor sits right after `receiver.` — the two candidate sources
    # answer genuinely different questions (a bare identifier vs. a
    # receiver's members) and neither should suppress the other.
    def completion_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      return { isIncomplete: false, items: [] } unless document

      position = params.fetch(:position)

      # A sigil, or any name, inside a string or a comment is text.
      # The prefix is read from the characters to the left and cannot
      # tell the two apart, so typing an address into a string opened
      # the class's instance variables. `#inside_string_or_comment?`
      # is the same mask the `def` scan and the call scan already ask;
      # this was the third reader of that question and the only one
      # that did not ask it.
      if inside_string_or_comment?(document, document.position_to_char_offset(position))
        return { isIncomplete: false, items: [] }
      end
      prefix = word_prefix_at_position(document, position)

      namespace = constant_path_before(document, position, prefix)
      return { isIncomplete: false, items: constant_items(namespace, prefix, document, position) } if namespace

      # After a receiver dot the question is "what can be called on this
      # exact type", and the bare-prefix sources -- whose whole difficulty
      # is that they match too much -- must not be mixed into it.
      #
      # The test is whether there *is* a dot, not whether the member path
      # found anything. A receiver whose type is Unknown is the ordinary
      # case, and gating on the empty answer offered `thing.art` every
      # local named `article`.
      if receiver_dot_before?(document, position)
        return { isIncomplete: false, items: member_completion_items(document, position, prefix) }
      end
      # Completion after `@` was built during 0.2.1's review loop and
      # deferred to 0.3.0 with the capability row that named it. It
      # answers here now: the sigil is part of the prefix, `@` is no
      # longer a bound one, and the scope carries the class's instance
      # variables rather than only the method's (`024.86`).
      # A bare identifier is what the workspace and Kernel sources answer
      # about. `:symbol` and the name in a `def` are not bare identifiers,
      # and each was answered with every constant starting with the same
      # letters.
      globals = global_variable_items(document, position, prefix)
      return { isIncomplete: false, items: globals } if globals
      return { isIncomplete: false, items: [] } if bound_prefix_before?(document, position)

      route_items =
        if prefix.empty?
          []
        else
          @route_registry.completion_names(prefix).map do |name|
            { label: name, kind: 3,
              sortText: Semantic::PrefixCompletion.sort_text(
                Semantic::PrefixCompletion::GROUP_ROUTE_HELPER, name
              ) }
          end
        end
      bare = @prefix_completion.items(document: document, position: position, prefix: prefix,
                                      nesting: nesting_at(document, position),
                                      initial_env: view_initial_env(document.uri),
                                      inherited: prefix.start_with?("@") ? inherited_variables(document, position) : [])
      { isIncomplete: bare.incomplete, items: keyword_argument_items(document, position, prefix) + route_items + bare.items }
    end

    # The namespace in front of a constant being typed: "Shop" in
    # `Shop::It`, "" in `::It`, nil where there is none.
    def constant_path_before(document, position, prefix)
      return nil if prefix.start_with?("@")

      before = document.text[0...(document.position_to_char_offset(position) - prefix.length)]
      line = before[(before.rindex("\n") || -1) + 1..]
      line[/(?<![\w:.])((?:::)?[A-Z]\w*(?:::[A-Z]\w*)*)::\z/, 1] || (line.match?(/(?<![\w:)\]}?!])::\z/) ? "" : nil)
    end

    def constant_items(namespace, prefix, document, position)
      nesting = nesting_at(document, position)
      lookup = Diagnostics::ConstantLookup.in(@analysis.semantic_context(route_registry: @route_registry))
      holder = namespace.empty? ? nil : lookup.resolve(namespace, nesting: nesting) || Index::SymbolId.bare_name(namespace)
      @constant_names.in(holder, prefix).map do |entry|
        Semantic::PrefixCompletion.constant_item(entry).merge(sortText: entry.name)
      end
    end

    def nesting_at(document, position)
      root = @local_inferencer.analysis_of(document, view_initial_env(document.uri)).root
      Features::SyntaxPath.new(root, document.position_to_byte_offset(position)).nesting
    end

    # Replaces the `$` along with the word: an editor's idea of a word
    # leaves it out.
    def global_variable_items(document, position, prefix)
      offset = document.position_to_char_offset(position) - prefix.length
      return nil unless offset.positive? && document.text[offset - 1] == "$"

      range = { start: document.char_offset_to_position(offset - 1), end: position }
      names = document.text.scan(/\$[a-zA-Z_]\w*/) - ["$#{prefix}"]
      (names + @signatures.global_names).uniq.select { |name| name.start_with?("$#{prefix}") }.sort.map do |name|
        { label: name, kind: Semantic::PrefixCompletion::KIND_VARIABLE, filterText: name, textEdit: { range: range, newText: name } }
      end
    end

    # The keyword arguments the call around the cursor still takes.
    def keyword_argument_items(document, position, prefix)
      return [] if prefix.start_with?("@")

      call = enclosing_call_name_range(document, position) or return []
      written = document.text[call.end...(document.position_to_char_offset(position) - prefix.length)]
      return [] unless written.match?(/[(,]\s*\z/)

      names = method_signature_help(document, position, document.text[call]).fetch(:signatures).flat_map do |signature|
        signature[:parameters].filter_map { |parameter| parameter_text(signature, parameter)[/\A\??(\w+):/, 1] }
      end
      names.uniq.reject { |name| written.match?(/(?<!\w)#{name}:(?!:)/) }.select { |name| name.start_with?(prefix) }.map do |name|
        { label: "#{name}:", kind: Semantic::PrefixCompletion::KIND_VARIABLE, insertText: "#{name}: ", detail: "keyword argument",
          sortText: Semantic::PrefixCompletion.sort_text(Semantic::PrefixCompletion::GROUP_LOCAL, name) }
      end
    end

    def parameter_text(signature, parameter)
      label = parameter[:label]
      label.is_a?(Array) ? signature[:label][label[0]...label[1]] : label
    end

    # `QueryService#members_of` already decides which members only one
    # branch of a union has, and already sorts those last. The response
    # threw it away: every item carried the same four keys, so `upcase`
    # on `cond ? "s" : 1` -- which raises NoMethodError on the Integer
    # branch -- looked exactly like `succ`, which both branches have
    # (`024.88`).
    #
    # The bare-prefix list met this and solved it: "`sortText` is what the
    # editor actually orders by -- it will re-sort the array otherwise --
    # so the group index is rendered into it rather than left implicit in
    # the array order". Same mechanism and the same formatter here, rather
    # than a second string format that would have to agree with it.
    #
    # These are their own bands, not `PrefixCompletion`'s: that scale
    # orders locals, self-methods, constants and Kernel in one list, and
    # this is a different list answering a different question.
    MEMBER_ON_EVERY_BRANCH = 0
    MEMBER_ON_ONE_BRANCH = 1

    def member_completion_items(document, position, prefix)
      return [] unless receiver_dot_before?(document, position)

      receiver_type = at_least_an_object(receiver_type_before_dot(document, position))

      # **The one enumeration with a receiver in front of it.** Ruby
      # refuses a private method called that way, and RBS says which
      # they are -- `fork`, `exec`, `abort`, `exit!`, `eval`,
      # `initialize` and `puts` are all `:private` on `Object`.
      # Offering them put 69 of 121 labels on a plain Ruby class that
      # raise when picked (`024.99`).
      #
      # Asked for here rather than defaulted on in `#members_of`:
      # every other caller is a bare prefix, which is the one place
      # Ruby *does* let those be called, and making the filter the
      # default dropped `puts` from the top level of every file.
      @query_service.members_of(receiver_type, prefix: prefix,
                                context: { explicit_receiver: true }).map do |member|
        item = { label: member.name, kind: COMPLETION_KIND.fetch(member.origin, 1), detail: member.detail&.to_s,
                 sortText: Semantic::PrefixCompletion.sort_text(
                   member.conditional ? MEMBER_ON_ONE_BRANCH : MEMBER_ON_EVERY_BRANCH, member.name
                 ),
                 data: Features::CompletionData.of_method(receiver_type, member.name) }
        snippet = completion_snippet(member)
        item.merge(snippet ? { insertText: snippet, insertTextFormat: SNIPPET_INSERT_FORMAT } : {})
      end
    end

    # Whatever a value nothing says the type of turns out to be, it answers
    # what every object does.
    def at_least_an_object(type)
      members = type.is_a?(Types::Union) ? type.members : [type || Types::UNKNOWN]
      Types.normalize_union(members.map { |member| member.is_a?(Types::Unknown) ? Types.core("Object") : member })
    end

    # LSP InsertTextFormat.Snippet: `$1`/`${1:name}` become tab stops
    # rather than literal text.
    SNIPPET_INSERT_FORMAT = 2

    # Accepting a completion should leave the cursor where the next thing
    # gets typed, not at the end of a bare name the user then has to add
    # parentheses to. Three cases, because we know three different amounts
    # about a method:
    #
    # - parameter names known (workspace source): each becomes a tab stop,
    #   so `takes_two` completes to `takes_two(first, second)` and Tab
    #   moves between them;
    # - takes arguments but names unknown: Rails' own methods are nearly
    #   all `(*, **, &)`, so there is nothing to name -- open the
    #   parentheses and put the cursor inside, `where($1)`;
    # - takes nothing: insert the bare name. `save()` is not how Ruby is
    #   written, and an editor that produces it is worse than one that
    #   inserts plain text.
    # **What a call looks like, which is not what a declaration looks
    # like.** Each parameter arrives as `[name, keyword?]`; a keyword one
    # is written `name: ${n:name}`, because the snippet is text the author
    # will run and `take(${1:required})` does not bind to
    # `def take(required:)` (`024.339`).
    def completion_snippet(member)
      parameters = member.parameters
      return "#{member.name}($1)" if parameters == :unknown_arity
      return nil if parameters.nil? || parameters.empty?

      stops = parameters.each_with_index.map do |parameter, index|
        name, keyword = parameter
        stop = "${#{index + 1}:#{name}}"
        keyword ? "#{name}: #{stop}" : stop
      end
      "#{member.name}(#{stops.join(', ')})"
    end

    # Finds the call whose argument list the cursor is inside by scanning
    # backward for an unmatched `(`, then reads the identifier immediately
    # before it, and (Task 013) the receiver just before *that*, if any —
    # "route/通常method/RBSでSignature Helpが統一的に動く": a route helper
    # call is tried first (it has no Types receiver at all to look up
    # through QueryService), then an ordinary/RBS method call through
    # QueryService#signatures_of.
    def signature_help_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      return { signatures: [] } unless document

      position = params.fetch(:position)
      method_name = enclosing_call_name(document, position)
      return { signatures: [] } unless method_name

      # The guard belongs here rather than inside `#method_signature_help`:
      # a route helper answered first and never reached it, so writing
      # `def post_path(record)` -- overriding a route helper is ordinary
      # Rails -- popped the *helper's* signature with `id` bolded.
      name_range = enclosing_call_name_range(document, position)
      return { signatures: [] } if name_range &&
                                   bound_prefix_before?(document, document.char_offset_to_position(name_range.end))

      help = route_signature_help(method_name) || method_signature_help(document, position, method_name)
      return help if help.fetch(:signatures).empty?

      signatures = help.fetch(:signatures)
      indices = signatures.map { |signature| active_parameter_index(document, position, name_range, signature) }
      active_sig = indices.find_index { |index| !index.nil? } || 0
      if indices.fetch(active_sig).nil?
        # The client defaults a nonnumeric activeParameter to zero. Keep
        # the signature text, but give it no parameter range to highlight.
        # The converter's behaviour is recorded in CLIENT_BEHAVIOUR.
        signatures = signatures.dup
        signatures[active_sig] = signatures.fetch(active_sig).merge(parameters: [])
      end

      help.merge(
        signatures: signatures,
        activeSignature: active_sig,
        activeParameter: indices.fetch(active_sig)
      )
    end

    def parameter_index_for(signature, argument_index, keyword: nil)
      labels = Array(signature[:parameters]).map do |parameter|
        label = parameter[:label]
        label.is_a?(Array) ? signature[:label][label[0]...label[1]] : label
      end
      return labels.find_index { |label| label.match?(/\A\??#{Regexp.escape(keyword)}:/) } if keyword

      positionals = labels.each_index.reject { |i| labels[i].match?(/\A(?:\??[[:alpha:]_][[:alnum:]_]*:|\*\*|&)/) }
      rest = positionals.find_index { |i| labels[i] == "..." || labels[i].start_with?("*") }
      if rest && argument_index >= rest
        # A trailing positional needs the completed argument list to locate
        # it. While typing, neither that slot nor the rest is certain.
        return rest == positionals.length - 1 ? positionals[rest] : nil
      end
      positionals[argument_index]
    end

    def route_signature_help(method_name)
      helper = @route_registry.find_by_method_name(method_name)
      return nil unless helper

      # `method_name` is exactly what the user typed (`post_path` or
      # `post_url` -- #find_by_method_name resolves both back to the same
      # helper), so the signature echoes that, not always path_helper
      # (docs/design/tasks/008.5-runtime-and-index-corrections.md).
      required_labels = helper.required_parts
      optional_labels = helper.optional_parts.map { |part| "#{part} = nil" }
      # `options = {}` is a parameter like the others: it was in the label
      # and not in `parameters`, so a cursor on the last argument indexed
      # past the end and highlighted nothing.
      all_labels = required_labels + optional_labels + ["options = {}"]
      {
        signatures: [
          {
            label: "#{method_name}(#{all_labels.join(', ')})",
            parameters: all_labels.map { |label| { label: label } }
          }
        ]
      }
    end

    def method_signature_help(document, position, method_name)
      name_range = enclosing_call_name_range(document, position)
      return { signatures: [] } unless name_range

      call_start = document.char_offset_to_position(name_range.begin)
      # A `def`'s own parentheses look exactly like a call's to a scan
      # that counts them, so the cursor between them answered with the
      # method being *declared*. Hover and go to definition were taught
      # this in 0.2.1 and signature help was not, while the changelog
      # named all three.
      return { signatures: [] } if bound_prefix_before?(document, document.char_offset_to_position(name_range.end))

      # With no receiver the call is on the enclosing `self`, the same
      # reading go-to-definition and bare-prefix completion take. Without
      # this, `takes(` inside the class that declares `takes` answered
      # nothing -- the third row whose example covered only the
      # receiver-qualified half of what it promises.
      receiver_type = receiver_type_before_dot(document, call_start) ||
                      @query_service.scope_at(document, call_start)&.implicit_self_type
      return { signatures: [] } unless receiver_type

      signatures = @query_service.signatures_of(receiver_type, method_name)
      { signatures: signatures }
    end

    def active_parameter_index(document, position, name_range, signature)
      tokens = structural_tokens(document)
      cursor = document.position_to_char_offset(position)
      open_paren_offset = name_range.end
      argument_start = open_paren_offset + 1

      param_index = 0
      depth = 0
      tokens.each do |offset, kind|
        next if offset <= open_paren_offset
        break if offset >= cursor

        case kind
        when :paren_open, :nest_open
          depth += 1
        when :paren_close, :nest_close
          depth -= 1 if depth.positive?
        when :comma
          if depth.zero?
            param_index += 1
            argument_start = offset + 1
          end
        end
      end
      # Read the current argument's label even when the caret is inside
      # that label. Braced hashes and strings do not start with a keyword.
      keyword = document.text[argument_start..][/\A(?:\s|\#[^\n]*\n)*([[:alpha:]_][[:alnum:]_]*):(?!=|:)/, 1]
      parameter_index_for(signature, param_index, keyword: keyword)
    end

    def enclosing_call_name(document, position)
      range = enclosing_call_name_range(document, position)
      return nil unless range

      document.text[range]
    end

    # The name of the call `position` is among the arguments of, as a range
    # of characters: the innermost of the two ways to write one.
    def enclosing_call_name_range(document, position)
      [parenthesised_call_name_range(document, position), command_call_name_range(document, position)].compact.max_by(&:begin)
    end

    def command_call_name_range(document, position)
      root = @local_inferencer.analysis_of(document, view_initial_env(document.uri)).root
      found = Features::CommandCall.name_at(root, document.text, document.position_to_byte_offset(position)) or return nil

      [found.begin, found.end].map { |offset| document.text.byteslice(0, offset).length }.then { |first, last| first...last }
    end

    # The char-offset Range of the identifier immediately before the
    # unmatched `(` enclosing `position`, or nil if there isn't one —
    # shared by #enclosing_call_name (which just wants the text) and
    # #call_name_position (Task 013, which needs the *position* to look
    # up a receiver before it).
    def parenthesised_call_name_range(document, position)
      text = document.text
      idx = document.position_to_char_offset(position) - 1
      # *Unmatched*, which this claimed and did not do: it stopped at the
      # first `(` going back, so a call that had already closed before the
      # cursor won. `takes(compute(1), 2)` answered with `compute`'s
      # signature from the closing paren onward, and on scaffolded Rails
      # `link_to "Edit", edit_article_path(@article), class: "btn"` showed
      # `edit_article_path`'s parameters for the rest of the line.
      #
      # Harmless while the receiverless path did not resolve -- every such
      # position has `(` rather than `.` before the name, so signature help
      # answered nothing. 0.2.0 gave that path a receiver (the enclosing
      # `self`) and turned silence into a wrong answer, which is the trade
      # this project takes the other way round.
      #
      # Over *code* only. Counting raw characters made `takes("smile :(",`
      # walk past the real call and answer nothing, and
      # `takes(label("x("), ` answer with `label` -- silence turned into a
      # wrong answer by the same depth count that was added to remove one.
      tokens = structural_tokens(document)
      cursor = idx + 1
      index = last_token_index_before(tokens, cursor)
      depth = 0
      idx = -1
      while index >= 0
        offset, kind = tokens[index]
        case kind
        # Everything that closes counts, and everything that opens
        # cancels one -- including a bracket or brace, because Prism
        # closes `puts (1)`'s parenthesis with the same token it closes a
        # call's, and an opener this scan ignored would leave that pair
        # unbalanced.
        when :paren_close, :nest_close then depth += 1
        # Never below zero: an *unmatched* opener -- the cursor inside a
        # literal whose call is still open -- drove the count negative,
        # so the scan walked past the real call and out into earlier
        # lines. `alpha([1, |2], 3)` answered nothing where 0.2.0
        # answered, and a cursor in a literal with no enclosing call at
        # all re-balanced against an earlier statement and answered with
        # a call it is nowhere near. There is no being more closed than
        # closed.
        when :nest_open then depth -= 1 unless depth.zero?
        when :paren_open
          if depth.zero?
            idx = offset
            break
          end
          depth -= 1
        end
        index -= 1
      end
      return nil if idx.negative?

      # The same `!`/`?` rule, read the other way: the character before a
      # call's `(` is the last of its *name*, so `refresh!(` has to give
      # up its `!` before the word scan starts or the name comes back
      # empty and signature help answers nothing.
      name_end = idx
      name_end -= 1 if name_end.positive? && METHOD_NAME_SUFFIXES.include?(text[name_end - 1])
      name_start = name_end
      name_start -= 1 while name_start.positive? && word_char?(text[name_start - 1])
      return nil if name_start == name_end

      name_start...(idx)
    end

    def call_name_position(document, position)
      range = enclosing_call_name_range(document, position)
      range && document.char_offset_to_position(range.begin)
    end

    # The character offsets of this document that are *code* — outside any
    # string or character literal and outside any `#` comment.
    #
    # One answer, shared by the two scans signature help runs, because
    # they are two questions about the same text and 0.2.1 shipped them
    # disagreeing: the comma count skipped strings, the scan that finds
    # the call did not, so `takes("a, b(", ` counted right and looked in
    # the wrong place. A single `#` in a string, or a single quote in a
    # comment, is enough to make two scanners diverge, so there is one.
    #
    # Line by line, and each line read forwards, because a quote cannot be
    # classified backwards: whether `"` opens or closes depends on how
    # many came before it. A string that spans lines (a heredoc, a `%w[]`
    # across lines) is therefore read as ending at its line — wrong, but
    # wrong in the direction the old code was already wrong in, and
    # signature help does not reach across one.
    #
    # The structural tokens of this document -- the parentheses, brackets,
    # braces and commas that are *code* -- as a sorted array of
    # `[offset, symbol]`, cached per document version.
    #
    # Both of signature help's scans used to walk the text one character
    # at a time, asking a per-character mask whether each was code. That
    # was correct and unusably slow: with the parens before the cursor
    # balanced there is no early exit, so the loop ran to offset 0, and
    # `text[idx]` on a string Ruby has classed as multibyte is not a
    # constant-time operation. Measured on a 603 KB file with one Japanese
    # comment in it: **8.0 s** to answer that there is no signature at
    # all, on a single-threaded server, with completion and diagnostics
    # queued behind it.
    #
    # Prism already told us which tokens these are while building the
    # mask, so keeping *them* instead of a set of every code offset makes
    # both scans walk parentheses rather than characters -- and the
    # multibyte cost disappears with the character indexing. `%w(`'s
    # parenthesis never appears here because Prism lexes it as a string
    # delimiter, which is the same reason the mask existed.
    #
    # `#{` and `}` are kept as a brace pair: they nest and balance like
    # any other, and what is written between them is real Ruby.
    # Prism gives the *same character* different token types depending on
    # what it opens, and every one of them has to be here or the depth
    # count goes wrong in one direction only: an unmapped opener still
    # meets a mapped closer. An array literal opens `BRACKET_LEFT_ARRAY`,
    # a block's brace is `BRACE_LEFT` but a lambda's is `LAMBDA_BEGIN`,
    # and `puts (1)` opens `PARENTHESIS_LEFT_PARENTHESES` -- so
    # `takes([1, 2, 3], ` counted the literal's commas as this call's and
    # bolded a parameter two along.
    #
    # A parenthesised *expression* is deliberately `:nest_open` rather
    # than `:paren_open`: it is not a call's argument list, so the scan
    # looking for the enclosing call must pass through it rather than
    # stop at it.
    STRUCTURAL_TOKENS = {
      PARENTHESIS_LEFT: :paren_open, PARENTHESIS_RIGHT: :paren_close,
      PARENTHESIS_LEFT_PARENTHESES: :nest_open,
      # What Prism 2 calls the openers that have a name of their own there.
      PARENTHESIS_LEFT_GROUPING: :nest_open, BRACE_LEFT_ARGUMENT: :nest_open, BRACE_LEFT_HASH: :nest_open,
      BRACKET_LEFT: :nest_open, BRACKET_LEFT_ARRAY: :nest_open, BRACKET_RIGHT: :nest_close,
      BRACE_LEFT: :nest_open, LAMBDA_BEGIN: :nest_open, BRACE_RIGHT: :nest_close,
      EMBEXPR_BEGIN: :nest_open, EMBEXPR_END: :nest_close,
      COMMA: :comma
    }.freeze

    def structural_tokens(document)
      key = [document.uri, document.version, document.text.length]
      return @structural_tokens_value if @structural_tokens_key == key

      @structural_tokens_key = key
      @structural_tokens_value = compute_structural_tokens(document.text)
    end

    def compute_structural_tokens(text)
      found = Prism.lex(text).value.filter_map do |token, _state|
        kind = STRUCTURAL_TOKENS[token.type]
        kind && [token.location.start_offset, kind]
      end
      to_character_offsets(text, found)
    rescue StandardError
      []
    end

    # Prism reports byte offsets and every caller here counts characters.
    # They are the same number until the file contains one multibyte
    # character, and converting each offset with `byteslice(0, n).length`
    # is O(offsets x filesize) -- which is why one Japanese comment made a
    # 265 KB file cost 3.4 seconds per keystroke while its ASCII twin cost
    # 150 ms, and why it got four times worse with every doubling. One
    # pass over the string converts all of them.
    def to_character_offsets(text, entries)
      return entries if entries.empty? || text.bytesize == text.length

      mapping = {}
      byte = 0
      character = 0
      text.each_char do |char|
        mapping[byte] = character
        byte += char.bytesize
        character += 1
      end
      mapping[byte] = character
      entries.map { |entry| entry.map { |value| value.is_a?(Integer) ? mapping.fetch(value, value) : value } }
    end
    # The index of the last structural token at or before `offset`.
    def last_token_index_before(tokens, offset)
      (tokens.bsearch_index { |token| token.first >= offset } || tokens.length) - 1
    end

    # Whether `offset` falls inside a string, a regexp, a heredoc or a
    # comment. Only the `@` completion asks this -- a YARD `@param` tag or
    # an `@` inside a string is nobody typing an instance variable -- and
    # it asks about one offset per request, so the spans are kept rather
    # than a per-character mask.
    NON_CODE_TOKEN_PREFIXES = %w[STRING_ REGEXP_ HEREDOC_ EMBDOC_ PERCENT_ SYMBOL_ WORDS_SEP].freeze
    NON_CODE_TOKEN_TYPES = %i[COMMENT CHARACTER_LITERAL].freeze

    def inside_string_or_comment?(document, offset)
      key = [document.uri, document.version, document.text.length]
      unless @non_code_spans_key == key
        @non_code_spans_key = key
        @non_code_spans_value = compute_non_code_spans(document.text)
      end
      @non_code_spans_value.any? { |start, finish| offset >= start && offset < finish }
    end

    def compute_non_code_spans(text)
      found = Prism.lex(text).value.filter_map do |token, _state|
        name = token.type.to_s
        next unless NON_CODE_TOKEN_TYPES.include?(token.type) ||
                    NON_CODE_TOKEN_PREFIXES.any? { |prefix| name.start_with?(prefix) }

        [token.location.start_offset, token.location.end_offset]
      end
      to_character_offsets(text, found)
    rescue StandardError
      []
    end

    # If `position` sits on an identifier immediately preceded by `.`
    # (`receiver.|method`, cursor anywhere in "method"), returns the
    # receiver expression's own type — computed by querying #type_at
    # exactly at the `.`'s position, which #infer_at resolves to whatever
    # node the `.` falls inside (the receiver, never the call itself).
    # This is the one piece of position math Hover/Completion/Signature
    # Help all share, which is what actually makes Task 013's "同一式に
    # ついてHoverとCompletionが同じreceiver型を利用する" true rather than
    # just documented.
    # Whether the identifier under the cursor is spoken for -- by a sigil
    # that makes it a variable or a symbol rather than a name to resolve,
    # or by a `def` that makes it a name being *declared*.
    # `@` left this list in 0.3.0: an instance variable is a name this
    # engine can now answer about, which is what the row `024.86`
    # carries promises. `$` and `:` stay -- a global and a symbol are
    # still names nothing here tracks, and answering them with every
    # constant that starts the same way is the failure this guard
    # exists for.
    BOUND_PREFIX_SIGILS = %w[$ :].freeze

    # `@@count` is a class variable, and this engine tracks none. It
    # stays bound, which single `@` no longer is.
    CLASS_VARIABLE_SIGIL = "@@"

    def bound_prefix_before?(document, position)
      text = document.text
      offset = document.position_to_char_offset(position)

      left = offset
      # A Ruby method name can end in `!` or `?`, and stopping at one left
      # the scan looking at the sigil rather than at what precedes the
      # name -- so `def save!(a|)` answered with the method being
      # *declared*.
      left -= 1 if left.positive? && METHOD_NAME_SUFFIXES.include?(text[left - 1])
      left -= 1 while left.positive? && word_char?(text[left - 1])
      return false unless left.positive?

      # The character immediately before the word answers all of them,
      # `@@count` included -- its nearest neighbour is still an `@`.
      return true if BOUND_PREFIX_SIGILS.include?(text[left - 1])
      return true if text[(left - 2)...left] == CLASS_VARIABLE_SIGIL

      # `undef` names a method the same way `def` does -- a name being
      # declared or removed, not one to resolve. The boundary is `def`
      # the keyword rather than the three letters: `predef use` is an
      # ordinary call and still gets the workspace's answer.
      #
      # `def self.` and `def Foo.` are the same declaration with a
      # receiver written between, which the anchor below cannot see past.
      keyword = text[...left].rindex(/(?:\A|[^\w.])(?:un)?def\s+(?:[A-Za-z_][\w:]*\.)?\z/)
      return false unless keyword

      # Over *code* only. `\s+` spans newlines, so a comment whose last
      # word happens to be `def` -- "# a def", "# undef this later" --
      # silenced signature help and completion on the identifier below it,
      # with nothing to tell the user why. The same mistake the call scan
      # made until it was given this mask.
      !inside_string_or_comment?(document, text[...left].rindex(/(?:un)?def/) || keyword)
    end

    def receiver_dot_before?(document, position)
      text = document.text
      offset = document.position_to_char_offset(position)

      left = name_start_offset(text, offset)
      # `1..` is a range being written.
      left.positive? && text[left - 1] == "." && (left < 2 || text[left - 2] != ".")
    end

    def receiver_known?(document, position)
      type = receiver_type_before_dot(document, position, likely: false)
      !type.nil? && !(type.is_a?(Types::Union) && type.members.any?(Types::Unknown))
    end

    # `likely` takes a guess where nothing says: for offering, not telling.
    def receiver_type_before_dot(document, position, likely: true)
      text = document.text
      offset = document.position_to_char_offset(position)

      left = name_start_offset(text, offset)
      return nil if left.zero? || text[left - 1] != "."

      # What is before the dot, which can be `&.` and can start a line.
      left -= 1
      left -= 1 if left.positive? && text[left - 1] == "&"
      left -= 1 while left.positive? && text[left - 1].match?(/\s/)
      dot_position = document.char_offset_to_position(left)
      # An `@ivar` in a template gets its type from the controller action
      # that assigned it, and that arrives as the initial environment --
      # nothing in the template itself assigns it. Hover has always passed
      # it (H3); completion and go-to-definition, which share this helper,
      # did not, so `@article.` in a view completed to nothing while
      # hovering the same `@article` answered `Article`. Task 013 records
      # "hover and completion use the same receiver type" as the rule.
      #
      # Only the environment: `document` here has already been through
      # `#analyzable_document`, so the ERB is extracted, and extracting a
      # second time is what the view-hover defect was made of.
      # The same environment the `@` list is built from, for the same
      # reason: a scaffolded controller assigns `@article` in a
      # `before_action` and uses it in `edit`, `update` and `destroy`, so
      # a walk that only sees the current method body finds nothing. 0.2.1
      # gave the `@` list that environment and left this one behind, which
      # produced the disagreement it had just spent the release removing
      # elsewhere: the `@` popup said `Article` and `@article.` a
      # keystroke later offered nothing.
      environment = view_initial_env(document.uri)
      type = if likely
               @query_service.likely_type_at(document, dot_position, initial_env: environment)
             else
               @query_service.type_at(document, dot_position, initial_env: environment)
             end
      type == Types::UNKNOWN ? nil : type
    end

    def word_at_position(document, position)
      text = document.text
      offset = document.position_to_char_offset(position)

      left = name_start_offset(text, offset)
      right = offset
      right += 1 while right < text.length && word_char?(text[right])
      # A Ruby method name can end in `!` or `?`, and stopping at them
      # looked up `destroy` for `destroy!`: hover opened an empty popup
      # and F12 said "No definition found", on the names a Rails
      # controller is mostly made of. Only one, only at the end -- that is
      # all Ruby allows, and `a ? b : c` must not be swallowed, which is
      # why the scan does not start here.
      right += 1 if right > left && METHOD_NAME_SUFFIXES.include?(text[right])

      return nil if left == right

      text[left...right]
    end

    METHOD_NAME_SUFFIXES = ["!", "?"].freeze

    # Where the name containing -- or ending at -- `offset` starts.
    #
    # Every scan in this file that walks left off a name needs the same
    # two rules, and four consecutive rounds of review found them missing
    # from one place at a time: a Ruby name may end in `!` or `?`, and
    # such a character belongs to the name only when a word character
    # precedes it, because the `!` of `!ready` is negation. Written once
    # so that the next caller cannot get a different answer, which is how
    # each of those four rounds happened.
    def name_start_offset(text, offset)
      left = offset
      left -= 1 if left > 1 && METHOD_NAME_SUFFIXES.include?(text[left - 1]) && word_char?(text[left - 2])
      left -= 1 while left.positive? && word_char?(text[left - 1])
      left
    end

    # 024.86, and the roadmap's "the moment you type the sigil": an
    # `@` is part of the name being typed, not a boundary before it.
    # Without it the prefix at `@` is the empty string, which matches
    # every name in scope and therefore none of the ivars -- the
    # completion had the names and could not select them.
    #
    # Only leading, and only one: `@@x` is a class variable and `a@b`
    # is not an identifier, so the sigil is taken where a name can
    # start and nowhere else.
    def word_prefix_at_position(document, position)
      text = document.text
      offset = document.position_to_char_offset(position)

      left = offset
      left -= 1 while left > 0 && word_char?(text[left - 1])
      # One statement, not two identical lines. Written as two, either could
      # be deleted with the other still answering, so neither was pinned --
      # measured, and the fixture could not tell the two behaviours apart
      # because a single `@` needs only one of them.
      left -= 1 while left.positive? && text[left - 1] == "@"
      text[left...offset]
    end

    def word_char?(char)
      !char.nil? && char.match?(/[A-Za-z0-9_]/)
    end

    def workspace_symbol_result(params)
      query = params.fetch(:query, "")
      @workspace_index.search(query, limit: 100).map do |match|
        {
          name: match[:symbol_id].name.to_s.split("::").last,
          kind: Index::DocumentSymbolBuilder::SYMBOL_KIND.fetch(match[:symbol_id].kind, 13),
          location: { uri: match[:uri], range: match[:location] }
        }
      end
    end

    def handle_did_change_watched_files(params)
      reanalyze = []
      changed_models = Set.new
      needs_routes_refresh = false
      needs_restart = false
      needs_full_models_refresh = false
      needs_signature_reload = false

      params.fetch(:changes, []).each do |change|
        uri = change.fetch(:uri)
        if signature_file?(uri)
          needs_signature_reload = true
        elsif change.fetch(:type) == FILE_CHANGE_DELETED && @document_store.fetch(uri: uri).nil?
          @index_mutation_mutex.synchronize { remove_index_contribution(uri) }
          # And retract what the workspace pass published for it. Before
          # 0.2.0 an unopened file had no diagnostics and there was
          # nothing to clear; now the Problems panel would keep a finding
          # about a file that no longer exists, and nothing else ever
          # publishes for that uri again -- `WorkspaceDiagnostics#publish_for`
          # returns early on a path that is gone. A rename arrives here as
          # a delete plus a create, so this is not only the `git checkout`
          # case.
          clear_findings(uri)
        elsif @document_store.fetch(uri: uri).nil?
          # An open buffer is always authoritative over what's on disk; only
          # reindex from disk for files nobody currently has open.
          #
          # **And only for files this workspace may index.** `ColdIndexer`
          # refuses a path that resolves outside the root, and this
          # entrance did not -- `#reindex_from_disk`'s `File.file?` follows
          # a link, so a `linked.rb` inside the workspace pointing outside
          # was refused at startup and read on the next notification. A
          # watcher notification is not permission for an arbitrary path,
          # and an untrusted workspace runs this path (`024.336`).
          #
          # Anything already indexed under the old resolution goes with
          # it: this notification *is* the news that it no longer resolves
          # where it did, and standing behind the old contribution would
          # be answering from a file this server may not read.
          if indexable_from_disk?(uri)
            reanalyze << uri if reindex_from_disk(uri)
          else
            @index_mutation_mutex.synchronize { remove_index_contribution(uri) }
            clear_findings(uri)
          end
        end

        needs_restart ||= stopped_the_application?(uri)
        case classify_rails_change(uri)
        when :routes then needs_routes_refresh = true
        when :restart then needs_restart = true
        when :schema then needs_full_models_refresh = true
        else
          model_name = model_name_for(uri)
          changed_models << model_name if model_name
        end
      end

      # Under @index_mutation_mutex like every other mutation of shared
      # index state: this swaps the whole signature environment out from
      # under readers and empties the summary cache derived from it. Off
      # the lock, a request thread could read a method summary computed
      # from the pre-reload environment and store it *after* the clear,
      # leaving a stale entry that nothing else invalidates.
      if needs_signature_reload
        @index_mutation_mutex.synchronize do
          @gem_signature_paths = gem_signature_paths
          reload_signatures
        end
        # **And then ask for the answers to be said again** (`024.344`).
        # The environment and the summary cache were both updated and
        # nothing published: editing `sig/typed.rbs` from `(Integer)` to
        # `(String)` left the open `take(1)` showing no argument-type
        # report until the file was touched. A signature change has no
        # bounded dependency set -- any open file may name the type -- so
        # every open document is queued, and the settled queue is what
        # keeps that from costing a pass per keystroke.
        @document_store.open_documents.each { |document| note_analysis_needed(document.uri) }
      end

      # Deduplicated across the whole batch — a git checkout or branch
      # switch can touch dozens of files in one notification, and without
      # this a restart (or the same model) would otherwise be requested
      # once per file instead of once per batch.
      refresh_source_models if needs_full_models_refresh || !changed_models.empty?
      start_library_index if params.fetch(:changes, []).any? { |change| lockfile?(change.fetch(:uri)) }
      maybe_restart_agent if needs_restart
      return if needs_restart # a restart already refreshes everything

      with_ready_agent("config/routes.rb") { refresh_routes } if needs_routes_refresh
      # A schema-wide change (a migration, `db/schema.rb`/`structure.sql`
      # regenerated) can alter any model's columns, not just one whose own
      # file changed — a full model-table refresh subsumes any individual
      # #refresh_models call this same batch would otherwise also trigger,
      # so it takes priority and the per-file path is skipped
      # (docs/design/tasks/008.6-agent-and-index-hardening.md).
      if needs_full_models_refresh
        with_ready_agent("db/schema.rb") { refresh_all_models }
      elsif !changed_models.empty?
        with_ready_agent("app/models/*") { refresh_models(changed_models) }
      end

      # One pass over the whole batch, after it is indexed, rather than a
      # thread per file while it is being indexed. `WorkspaceDiagnostics`
      # already checks its token between files, so a newer batch
      # supersedes this one instead of queueing behind it.
      analyze_changed_files_later(reanalyze)
    end

    # A batch of changed files, on one thread. Deliberately *not* through
    # `begin_pass`/`run`: that takes the single generation a workspace
    # pass is identified by, which supersedes the pass in flight -- and
    # unlike every other caller that supersedes one, this has no
    # replacement to start, so a `git pull` landing during the first pass
    # ended it and the rest of the workspace was never analysed.
    #
    # `publish_for` is what a pass does per file anyway: it skips an open
    # buffer and a path that is gone, and reports its own failures. The
    # list is bounded by the notification, so it needs no cap and nothing
    # needs to supersede it.
    def analyze_changed_files_later(uris)
      return if uris.empty?

      @background_tasks.track_thread(Thread.new do
        uris.each { |uri| @workspace_diagnostics.publish_for(uri) }
      rescue StandardError => e
        @logger.error("failed to analyze changed files: #{e.class}: #{e.message}")
      end)
    end

    SCHEMA_FILE_PATTERNS = [%r{db/schema\.rb\z}, %r{db/structure\.sql\z}, %r{db/migrate/}].freeze

    def signature_file?(uri)
      path = UriUtil.to_path(uri) || uri
      path.end_with?(".rbs", ".rbi")
    end

    def lockfile?(uri) = uri.end_with?("/Gemfile.lock", "/gems.locked", "/#{Library::SignatureCollection::LOCKFILE}")

    # Reads the application's schema and models, which needs neither the
    # application running nor permission to run it.
    def refresh_source_models
      return unless @workspace_root

      @source_models ||= Models::SourceModels.new(root: @workspace_root, workspace_index: @workspace_index,
                                                  hierarchy_index: @hierarchy_index)
      @index_mutation_mutex.synchronize do
        responses = @source_models.responses { |uri| source_text(uri) }
        @method_summary_store.clear if @model_registry.replace_source(responses)
      end
    rescue StandardError => e
      @logger.error("failed to read the application's models: #{e.class}: #{e.message}")
    end

    def source_text(uri)
      open = @document_store.fetch(uri: uri)
      return open.text if open

      path = UriUtil.to_path(uri)
      path && File.file?(path) ? File.read(path, encoding: Encoding::UTF_8) : ""
    end

    def classify_rails_change(uri)
      path = UriUtil.to_path(uri) || uri
      return :routes if path.end_with?("config/routes.rb")
      return :restart if path.end_with?("Gemfile.lock") || path.include?("config/initializers/")
      return :schema if SCHEMA_FILE_PATTERNS.any? { |pattern| pattern.match?(path) }

      nil
    end

    def model_name_for(uri)
      path = UriUtil.to_path(uri) || uri
      match = MODEL_FILE_PATTERN.match(path)
      return nil unless match

      match[:relative].split("/").map { |segment| Routes::ControllerNaming.camelize(segment) }.join("::")
    end

    # The read_sequence is fetched *before* reading the file, not after,
    # so ordering reflects when each disk read actually observed the
    # file's content, not when its #replace_file call happened to arrive
    # — see WorkspaceIndex#stale?'s comment
    # (docs/design/tasks/008.6-agent-and-index-hardening.md).
    # Returns whether the summary was applied, so a caller handling a
    # batch can collect the uris worth re-analysing and hand them to one
    # pass rather than starting one per file. Analysing here would put the
    # work on the dispatch thread; starting a thread per file put it on
    # the index mutex, which the dispatch thread needs for the *next*
    # file -- measured at 13.5s for a 200-file batch against 1.5s for the
    # indexing alone, with no request served meanwhile.
    # The automatic-indexing boundary, shared with `ColdIndexer` rather
    # than restated (`Index::WorkspaceBoundary`). Not applied inside
    # `#reindex_from_disk` itself: its other caller is a `didClose`, and a
    # file the user opened is theirs to open wherever it lives.
    def indexable_from_disk?(uri)
      Index::WorkspaceBoundary.inside?(root: @workspace_root, path: UriUtil.to_path(uri))
    end

    def reindex_from_disk(uri)
      path = UriUtil.to_path(uri)
      return unless path && File.file?(path)

      read_sequence = @workspace_index.next_read_sequence
      document = TextDocument.new(uri: uri, text: File.read(path, encoding: Encoding::UTF_8), version: nil,
                                   language_id: "ruby")
      summary = @parser_service.summarize(document).with(source: :disk, read_sequence: read_sequence)
      apply_file_summary(summary)
    rescue StandardError => e
      @logger.error("failed to reindex #{uri} from disk: #{e.class}: #{e.message}")
      # Explicitly, because the rescue's value would otherwise be the
      # logger's -- truthy for a real IO -- and a file that failed to
      # reindex would then be queued for analysis and fail there too.
      false
    end

    MODEL_FILE_PATTERN = %r{app/models/(?<relative>.+)\.rb\z}

    # docs/design/docs/04-runtime-agent.md section 9's invalidation rules,
    # scoped down to what actually needs Runtime Agent round-trips: routes
    # and models (a bare re-parse via #reindex_from_disk above already
    # covers everything WorkspaceIndex needs). No-ops entirely when no
    # Agent is running (never started, still starting, or degraded to
    # static-only) — there's nothing to refresh from. Only warns when
    # there's an Agent to begin with (started but not
    # currently :ready — e.g. mid-restart, or degraded to :static_only) so
    # a change is never silently dropped without a trace. A workspace with
    # no Agent at all (not Rails, or trust not yet granted) is the normal
    # case and stays quiet. A change arriving mid-restart is usually
    # harmless in practice — #restart_agent's own bootstrap fetches a full
    # fresh routes+models snapshot on completion, which normally already
    # reflects whatever this change was — but it's still logged since
    # "usually" isn't "always".
    def with_ready_agent(path)
      if agent_manager_ready?(@agent_manager)
        yield
      elsif @agent_manager
        @logger.warn("skipping Runtime Agent refresh for #{path}: agent not ready (status=#{@agent_manager.status})")
      end
    end

    # Unlike routes/model refresh, a restart is exactly the recovery
    # mechanism for an Agent that *isn't* :ready (:starting, or degraded
    # to :static_only after a failed boot) — gating it on #ready? the same
    # way would mean a workspace stuck in :static_only could never recover
    # from a Gemfile.lock fix without a full Core Server restart (reloading
    # the VS Code window). The only real precondition is that some Agent
    # was ever started for this workspace in the first place; a workspace
    # with none (not Rails, or trust not yet granted) has nothing to
    # restart and stays quiet, same as #with_ready_agent's nil case.
    #
    # Since `024.74` the guard is only that -- "nothing to restart". It
    # used to be load-bearing for trust as well, because an untrusted
    # workspace has no manager and so never reached the spawn; trust is
    # now asked in front of the spawn itself, where a caller cannot
    # forget it.
    def maybe_restart_agent
      restart_agent if @agent_manager
    end

    # Whether an application that is not running named this file when it
    # stopped.
    def stopped_the_application?(uri)
      return false if @agent_manager.nil? || agent_manager_ready?(@agent_manager)

      path = UriUtil.to_path(uri)
      !path.nil? && @agent_manager.respond_to?(:printed?) && @agent_manager.printed?(path)
    end

    # Re-draws routes via agent/reload, then re-fetches the routes section
    # so RouteRegistry reflects whatever changed — added, removed, or
    # edited (docs/design/tasks/006-routes-snapshot.md "reload後に削除route
    # が消える"). Runs on its own thread: both requests block on Agent I/O,
    # and nothing here may delay LSP responses.
    #
    # The whole refresh is serialized with every other refresh from this
    # Server. Its final write is guarded by @agent_restart_mutex and an
    # identity check against the *current* @agent_manager: this thread captured a
    # specific manager instance at call time, and if a restart (Gemfile.lock,
    # an initializer change) swaps in a fresh one — and fully repopulates
    # both registries — while this thread's own round trip was still in
    # flight, its (now stale, from the old Agent generation) result must
    # not land on top of the new Agent's already-current data
    # (docs/design/tasks/008.6-agent-and-index-hardening.md). `snapshot`
    # itself is also checked for nil separately from an empty routes list,
    # so a communication failure (timeout, degraded Agent) never gets
    # treated as "the app genuinely has zero routes" and wipes the
    # registry — it leaves the last-known-good routes in place instead.
    def refresh_routes
      agent_manager = @agent_manager
      route_registry = @route_registry
      logger = @logger
      mutex = @agent_restart_mutex
      refresh_mutex = @agent_refresh_mutex

      generation = claim_refresh_generation(:routes)

      @background_tasks.track_thread(Thread.new do
        # Checked *before* blocking on the mutex, not only after
        # acquiring it: a superseded refresh that waits its turn behind a
        # wedged Agent still occupies a thread for the whole timeout, so
        # checking only on the inside skipped the redundant work while
        # leaving the thread pile-up it was supposed to bound.
        next unless refresh_generation_current?(:routes, generation)

        refresh_mutex.synchronize do
          # Re-checked inside: a newer request may have arrived while
          # this thread was waiting for the lock.
          next unless refresh_generation_current?(:routes, generation)
          next unless agent_manager.reload(sections: ["routes"])

          snapshot = agent_manager.fetch_snapshot(sections: ["routes"])
          unless snapshot
            logger.warn("failed to fetch routes snapshot after routes.rb change; keeping last-known-good routes")
            next
          end

          mutex.synchronize do
            next unless agent_manager.equal?(@agent_manager)

            @index_mutation_mutex.synchronize { route_registry.replace(snapshot[:routes] || []) }
            # Same reason as #install_agent_snapshot: a file open right
            # now was diagnosed against the previous route table.
            republish_open_diagnostics
          end
        end
      rescue StandardError => e
        logger.error("failed to refresh routes after routes.rb change: #{e.class}: #{e.message}")
      end)
    end

    # Asks the Agent to reload models first (Rails' own autoloader
    # unload/reload for app/models -- docs/design/tasks/008.5-runtime-and-index-corrections.md)
    # before re-fetching each changed name, so a deleted or renamed
    # model's class is actually gone by the time #fetch_model asks about
    # it, instead of an agent/model NOT_FOUND response never coming
    # because the old class is still defined. A NOT_FOUND after that
    # reload removes the entry from ModelRegistry rather than leaving its
    # last-known columns/associations behind. One reload per batch (not
    # per model) -- a Rails reload is whole-app regardless of which
    # specific file triggered it.
    # Same stale-generation guard as #refresh_routes. All responses are
    # fetched before any are installed, then the whole changed-model batch
    # and its MethodSummaryStore invalidation become visible under one
    # semantic-index lock.
    def refresh_models(names)
      agent_manager = @agent_manager
      model_registry = @model_registry
      method_summary_store = @method_summary_store
      logger = @logger
      mutex = @agent_restart_mutex
      refresh_mutex = @agent_refresh_mutex

      enqueue_model_names(names)

      @background_tasks.track_thread(Thread.new do
        # Bow out *before* blocking on the mutex, the way #refresh_routes
        # and #refresh_all_models check their generation first. Without
        # this, the whole-section refreshes were bounded against a wedged
        # Agent but targeted model refreshes were not: every save under
        # app/models/ parked another thread on the mutex for the Agent's
        # full timeout (measured 10 blocked threads to routes' 1), each
        # holding a @background_tasks entry, all of them queued to redo
        # the identical drain. One waiter is enough; see
        # #claim_model_refresh_slot for why bowing out drops no names.
        next unless claim_model_refresh_slot

        refresh_mutex.synchronize do
          release_model_refresh_slot
          # Whichever thread gets here first refreshes every name queued
          # so far; the ones behind it find an empty set and exit.
          #
          # `outstanding` is the contract that makes "names are never
          # dropped, only batched" actually true: draining removes them
          # from @pending_model_names, so from here until each name has
          # been *successfully* committed this block owns them, and the
          # ensure below puts back whatever it still owns. Re-enqueuing
          # only on individually enumerated failure paths was not enough
          # -- `prepare_replace` raises on a malformed payload (which the
          # all-or-nothing commit is designed around) and a dying Agent
          # can raise mid-round-trip, and either unwound straight past
          # them to the rescue with the whole batch already gone. One bad
          # model then permanently suppressed every unrelated model that
          # happened to be batched with it.
          names = drain_model_names
          next if names.empty?

          outstanding = names.dup
          begin
            unless agent_manager.reload(sections: ["models"])
              # Routes already logged its equivalent failure; a dropped
              # model refresh left no trace at all, so stale model data
              # after a schema change looked like an inference bug.
              logger.warn("failed to reload models after a model change; keeping last-known-good models")
              next
            end

            # A nil response is a failed round trip, not "this model is
            # gone", so those names stay outstanding and get retried.
            responses = []
            unfetched = []
            names.each do |name|
              response = agent_manager.fetch_model(name: name)
              response ? responses << [name, response] : unfetched << name
            end
            unless unfetched.empty?
              logger.warn("failed to fetch #{unfetched.join(", ")} after a model change; will retry on the next change")
            end
            next if responses.empty?

            removals, upserts = responses.partition { |_name, response| response[:error] }
            prepared =
              begin
                model_registry.prepare_replace(upserts.to_h)
              rescue StandardError => e
                # A payload that cannot even be *built* is malformed data,
                # not a transient failure, so retrying it forever cannot
                # help -- and the ensure below would do exactly that,
                # re-enqueuing the whole batch including the bad name.
                # Every later drain then re-included it, raised again, and
                # re-enqueued again: one permanently malformed model
                # wedged every unrelated model for the life of the
                # process (verified: a well-formed `Post` queued after a
                # bad `Team` never landed, and never would).
                #
                # The name is isolated by preparing each payload alone --
                # a pure build with no side effects -- and dropped. The
                # batch still publishes nothing this pass, preserving the
                # all-or-nothing contract; what changes is that the next
                # pass is no longer poisoned. A model dropped this way
                # keeps its last-known-good entry and returns on its next
                # change, by which time the payload may be valid again.
                poisoned = upserts.filter_map do |name, response|
                  model_registry.prepare_replace({ name => response })
                  nil
                rescue StandardError
                  name
                end
                outstanding -= poisoned
                logger.error("dropping malformed model payload for #{poisoned.join(', ')}: #{e.class}: #{e.message}")
                raise
              end

            mutex.synchronize do
              # A restart replaced the Agent mid-flight; this batch is
              # stale, but the names still need refreshing.
              next unless agent_manager.equal?(@agent_manager)

              @index_mutation_mutex.synchronize do
                model_registry.commit_updates(prepared, removals: removals.map(&:first))
                method_summary_store.clear
              end
              # Committed: these names no longer need to go back.
              outstanding -= responses.map(&:first)
              republish_open_diagnostics
            end
          ensure
            enqueue_model_names(outstanding) unless outstanding.empty?
          end
        end
      rescue StandardError => e
        logger.error("failed to refresh models #{names.to_a.join(', ')}: #{e.class}: #{e.message}")
      end)
    end

    # A migration, `db/schema.rb`, or `db/structure.sql` change can alter
    # any model's columns/associations, not just one whose own file
    # changed, so this re-fetches every model in one bulk agent/models
    # round trip and installs it as a full generation-replace (mirroring
    # RailsBootstrap#populate_registries at startup) rather than looping
    # over a specific name list (docs/design/tasks/008.6-agent-and-index-hardening.md).
    # Same failure-preserves-last-known-good and stale-Agent-generation
    # guards as #refresh_routes/#refresh_models: a nil fetch (communication
    # failure) leaves the registry untouched instead of wiping it, and the
    # write is dropped if a restart has already replaced @agent_manager by
    # the time this round trip completes.
    def refresh_all_models
      agent_manager = @agent_manager
      model_registry = @model_registry
      method_summary_store = @method_summary_store
      logger = @logger
      mutex = @agent_restart_mutex
      refresh_mutex = @agent_refresh_mutex

      generation = claim_refresh_generation(:all_models)

      @background_tasks.track_thread(Thread.new do
        # See #refresh_routes: checked before blocking so a superseded
        # refresh does not sit on a thread for a whole Agent timeout.
        next unless refresh_generation_current?(:all_models, generation)

        refresh_mutex.synchronize do
          next unless refresh_generation_current?(:all_models, generation)

          unless agent_manager.reload(sections: ["models"])
            logger.warn("failed to reload models for a full refresh; keeping last-known-good models")
            next
          end

          models = agent_manager.fetch_all_models
          unless models
            logger.warn("failed to fetch models after a schema change; keeping last-known-good models")
            next
          end

          mutex.synchronize do
            next unless agent_manager.equal?(@agent_manager)

            responses_by_name = models.filter_map { |entry| entry[:name] && [entry[:name], entry] }.to_h
            @index_mutation_mutex.synchronize do
              model_registry.replace(responses_by_name)
              method_summary_store.clear
            end
          end
        end
      rescue StandardError => e
        logger.error("failed to refresh models after a schema change: #{e.class}: #{e.message}")
      end)
    end

    # Gemfile.lock and initializer changes can alter what's loaded at boot
    # in ways routes/model refresh alone can't recover from, so the whole
    # Agent process restarts (docs/design/docs/04-runtime-agent.md section 9:
    # "Gemfile.lock -> Core/Agent full restart", "config/initializers/** ->
    # Agent restart").
    #
    # Serialized on @agent_restart_mutex: two restart triggers arriving as
    # separate didChangeWatchedFiles notifications in quick succession
    # (e.g. `bundle install` touching Gemfile.lock, then a follow-up save)
    # each spawn their own thread here. Without the mutex, both would
    # capture the same starting @agent_manager, both stop it and start a
    # fresh process, and whichever thread finished last would overwrite
    # @agent_manager — orphaning the other thread's freshly-started Agent
    # process with nothing left to stop it (docs/11-risk-register.md R-08,
    # memory/process growth). Re-reading @agent_manager *inside* the lock
    # (not capturing it beforehand) means a second, serialized restart
    # correctly stops the process the first restart just started, instead
    # of a stale reference to the one from before either ran.
    #
    # The trust question is asked *here*, in front of the spawn, rather
    # than by each route to it (`024.74`). It used to be asked by
    # `restart_agent_result`, while `maybe_restart_agent` relied on its
    # `@agent_manager` guard and the scheduled retry on there having been
    # an Agent to lose -- three routes that all happened to be right,
    # which closed nothing against a fourth. Answers `nil` for a refusal
    # and the spawned Thread otherwise, so a caller that has to report
    # the refusal can.
    def restart_agent(retry_generation: nil)
      return nil unless trusted_for_execution?("restarting the Runtime Agent")

      bootstrap = @agent_bootstrap
      root = @workspace_root
      route_registry = @route_registry
      model_registry = @model_registry
      logger = @logger
      mutex = @agent_restart_mutex
      background_tasks = @background_tasks

      thread = Thread.new do
        mutex.synchronize do
          next if retry_generation && !scheduled_agent_retry_current?(retry_generation)

          @agent_manager&.stop
          # A class's ancestors cannot change without a restart, which is
          # precisely why they cannot survive one: what comes back may be
          # a different Gemfile, a different environment, and answering
          # from the old process would be answering about an application
          # that no longer exists. #reset also moves the registry's epoch,
          # which is what stops a fetch already in flight against the dying
          # process from landing afterwards and re-populating what was just
          # cleared -- answered names are never re-asked, so a stale answer
          # that got in would have been permanent.
          @ancestry_registry.reset
          # The gem index is the same kind of fact from the same process, and
          # was not dropped here until 0.3.1: a `bundle install` routes to a
          # restart, and the held index went on answering with the old gems'
          # method sets. Driven, with the fresh index as the control, that is a
          # report of `performed?` as a method that does not exist on a class
          # that has it -- a wrong answer, which section 0 ranks below saying
          # nothing.
          reset_gem_index
          manager = start_agent_bootstrap(
            bootstrap,
            root: root, logger: logger, route_registry: route_registry, model_registry: model_registry,
            on_unavailable: method(:handle_agent_unavailable),
            # See #maybe_start_agent's identical hook for why this
            # deliberately does not assign @agent_manager itself -- only
            # registers the manager with BackgroundTasks so it can be
            # reached/cancelled independently of whatever @agent_manager
            # currently holds (still the just-#stop-ped old manager, at
            # this point).
            on_manager_created: ->(created) { background_tasks.track_manager(created) }
          )
          @agent_manager = background_tasks.track_manager(coerce_agent_manager(manager))
        end
        if agent_manager_ready?(@agent_manager)
          @agent_supervisor.record_success
          cancel_scheduled_agent_retries
          # Only now is there an Agent to ask. The snapshot's own republish
          # already ran, from inside the bootstrap call above, while
          # @agent_manager was still unassigned -- so the unknown-method
          # check saw no Agent, did not defer, and reported the very false
          # positives this release removes. Everything open is answered
          # once more, with the Agent in place.
          #
          # This is the ordinary path, not a race: VS Code restores its
          # editors at startup and opens them immediately, while a real
          # Rails boot takes tens of seconds.
          republish_open_diagnostics
        end
      rescue StandardError => e
        logger.error("failed to restart runtime agent: #{e.class}: #{e.message}")
      end
      background_tasks.track_thread(thread)
    end

    # Always passes install_snapshot rather than sniffing whether the
    # bootstrap declares it. The reflection this replaces made a
    # load-bearing atomicity guarantee depend on a signature guess: any
    # bootstrap it guessed wrong about (a wrapper, a decorator, a
    # method_missing-backed object, a future signature change) silently
    # took RailsBootstrap's fallback branch, which commits routes and
    # models as two separate un-locked writes and never clears the method
    # summary store -- precisely the mixed state installing them together
    # exists to prevent. A capability this important is a contract, not
    # something to infer at runtime.
    def start_agent_bootstrap(bootstrap, **kwargs)
      bootstrap.start(install_snapshot: method(:install_agent_snapshot), **kwargs)
    end

    def install_agent_snapshot(routes:, models:)
      prepared_routes = @route_registry.prepare_replace(routes) if routes
      prepared_models = @model_registry.prepare_replace(models) if models
      @index_mutation_mutex.synchronize do
        @route_registry.commit_replace(prepared_routes) if prepared_routes
        if prepared_models
          @model_registry.commit_replace(prepared_models)
          @method_summary_store.clear
        end
      end
      republish_open_diagnostics
    end

    # Diagnostics are computed when a document is opened or changed, and
    # the answer depends on Rails data that arrives later: the extension
    # opens files as soon as it starts, seconds before the Runtime Agent
    # has reported a single route. Every `*_path` in an already-open file
    # was therefore marked unresolved permanently -- the only way to clear
    # it was to edit the file -- while a file opened afterwards was fine.
    #
    # So whenever that data lands, everything currently open is answered
    # again. Failures are per-document: one unparseable buffer must not
    # stop the rest being corrected.
    # Every caller of this is a place where the answers just changed for
    # reasons that have nothing to do with any one file -- the Runtime
    # Agent becoming ready or restarting, routes and models being
    # installed, trust being granted. All of them apply to the workspace
    # exactly as much as to the open buffers, and before 0.2.0 only the
    # buffers were re-asked because only the buffers were ever asked.
    #
    # Wired here rather than at each of the six call sites so a seventh
    # cannot be added that quietly refreshes half the workspace.
    def republish_open_diagnostics
      @document_store.open_documents.each do |document|
        publish_diagnostics(document)
      rescue StandardError => e
        @logger.error("failed to republish diagnostics for #{document.uri}: #{e.class}: #{e.message}")
      end
      start_workspace_diagnostics
    end

    def initialize_result
      {
        capabilities: {
          textDocumentSync: {
            openClose: true,
            change: 2 # Incremental, per LSP 3.17 TextDocumentSyncKind.
          },
          hoverProvider: true,
          documentSymbolProvider: true,
          definitionProvider: true,
          referencesProvider: true,
          documentHighlightProvider: true,
          callHierarchyProvider: true,
          typeDefinitionProvider: true,
          inlayHintProvider: true,
          codeActionProvider: true,
          documentOnTypeFormattingProvider: { firstTriggerCharacter: "\n" },
          implementationProvider: true,
          typeHierarchyProvider: true,
          foldingRangeProvider: true,
          selectionRangeProvider: true,
          renameProvider: { prepareProvider: true },
          workspaceSymbolProvider: true,
          completionProvider: { triggerCharacters: [".", ":", "@", "$"], resolveProvider: true },
          semanticTokensProvider: {
            legend: { tokenTypes: SemanticTokens::LEGEND, tokenModifiers: SemanticTokens::MODIFIERS },
            full: true
          },
          signatureHelpProvider: { triggerCharacters: ["(", ","] }
        },
        serverInfo: {
          name: "ovallsp",
          version: Ovallsp::VERSION
        },
        ovallspInfo: ovallsp_info
      }
    end

    # Task 023.2: everything the Extension's own version-compatibility
    # handshake needs to judge whether this Core is safe to keep talking
    # to, beyond the bare `serverInfo` LSP already has a slot for. Always
    # reports protocol/coreVersion/ruby identity (true regardless of
    # whether this is a packaged VSIX or a monorepo dev checkout); `build`
    # is only ever non-nil for a packaged VSIX, since a dev checkout has no
    # `PLATFORM_MANIFEST.json` to read it from (Ovallsp::BuildManifest
    # returns nil the same way VendorCompatibility already treats that
    # case -- "no information", not an error).
    def ovallsp_info
      manifest = Ovallsp::BuildManifest.load
      {
        coreVersion: Ovallsp::VERSION,
        protocol: {
          current: Ovallsp::ProtocolVersion::CURRENT,
          minimumClient: Ovallsp::ProtocolVersion::MINIMUM_CLIENT,
          maximumClient: Ovallsp::ProtocolVersion::MAXIMUM_CLIENT,
          minimumServer: Ovallsp::ProtocolVersion::MINIMUM_SERVER,
          maximumServer: Ovallsp::ProtocolVersion::MAXIMUM_SERVER
        },
        ruby: {
          engine: RUBY_ENGINE,
          version: RUBY_VERSION,
          platform: RUBY_PLATFORM
        },
        build: manifest && {
          commit: manifest["buildCommit"],
          target: manifest["buildTarget"],
          payloadSha256: manifest["payloadSha256"]
        }
      }
    end

    # Semantic highlighting (0.2.0). Answers `{ data: [] }` rather than
    # nil for a document it has nothing to say about: a null result tells
    # the client the request failed, and a client told that stops asking.
    def semantic_tokens_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = @document_store.fetch(uri: uri)
      return { data: [] } unless document

      { data: SemanticTokens.encode(document) }
    end

    # Task 013: a real, type-engine-backed hover. Deliberately conservative
    # about what it shows — "情報不足時は断定的な表示を避ける"
    # (docs/design/tasks/013-unified-semantic-queries-and-lsp-features.md):
    # an unresolved expression gets an empty hover, never a guessed one.
    def hover_result(params)
      uri = params.fetch(:textDocument).fetch(:uri)
      document = analyzable_document(@document_store.fetch(uri: uri))
      return empty_hover unless document

      analysis = @local_inferencer.analysis_of(document, view_initial_env(uri))
      card = hover_cards(document: document, analysis: analysis).card(params.fetch(:position))
      return empty_hover if card.empty?

      { contents: { kind: @markdown_hover ? "markdown" : "plaintext", value: @markdown_hover ? card.to_markdown : card.to_plain } }
    end

    def hover_cards(**at)
      Features::Hover.new(context: @analysis.semantic_context(route_registry: @route_registry), query_service: @query_service,
                          documentation: method(:documentation_at), **at)
    end

    # `024.127`. `null`, not an empty `Hover`. The protocol declares the
    # result `Hover | null` -- `docs/CLIENT_BEHAVIOUR.md` carries the row,
    # derived from the client's own `protocol.d.ts` -- so
    # `{contents: {value: ""}}` is a hover that *exists* and happens to be
    # blank, which a client may render a frame for. This answered the
    # empty object for a position inside a comment, on whitespace, or in a
    # document the store does not have.
    def empty_hover
      nil
    end

    # Whether the cursor is on the *message* of a call that was written
    # with no receiver -- `article_params`, not `thing.article_params` and
    # not the word `article_params` occurring in a comment.
    #
    # The question used to be "is there a `.` immediately before this
    # word", which every word in the file answers no to. Hover, go to
    # definition and signature help each took that as licence to look the
    # word up as a method on the enclosing `self`, so resting on prose
    # inside a comment, on the contents of a string, on a parameter name
    # in a `def`, or on a local variable sharing a name with a method
    # opened a popup asserting a call that is not there. Ruby's own rule
    # settles the last of those outright: a local in scope always wins
    # over a same-named method.
    #
    # `ParserService` already records every call site with its message
    # range and whether it had a receiver -- the same records Find
    # References resolves -- so this reads the answer instead of guessing
    # at it. A local read is a `LocalVariableReadNode` and produces no
    # call candidate at all; so do a comment, a string's contents and a
    # parameter name.
    def receiverless_call_at?(document, position)
      summary = @file_summaries[document.uri] || @parser_service.summarize(document)
      summary.reference_candidates.any? do |candidate|
        candidate.kind == :method_call && candidate.receiver.nil? && position_within?(candidate.location, position)
      end
    rescue StandardError
      false
    end

    # The comment block above a declaration, read from the buffer if the
    # file is open and from disk otherwise (0.2.0). Nothing indexes
    # comments: they live in the source, and this is the only place that
    # wants them.
    def documentation_at(location)
      uri = location[:uri]
      document = @document_store.fetch(uri: uri) || load_document_from_disk(uri)
      return nil unless document

      Documentation.above(document.text, location.dig(:range, :start, :line))
    rescue StandardError => e
      @logger.error("failed to read documentation for #{uri}: #{e.class}: #{e.message}")
      nil
    end

    # Fills in the signature and the documentation of the one item the
    # editor is actually showing (0.2.0).
    #
    # Reading the source for every candidate would put a file read per
    # item on the request path, for documentation the user sees for one of
    # them at most -- so the list carries only `data`, the receiver and
    # name this needs to find the declaration again.
    def completion_resolve_result(params)
      data = params[:data]
      return params unless data.is_a?(Hash)

      receiver = Features::CompletionData.receiver(data)
      return params unless receiver || data[:constant].is_a?(String)

      described = receiver ? hover_cards.method(receiver, data[:name]) : hover_cards.constant(data[:constant])
      detail = described.overloads.first || (described.title unless receiver)
      detail = "#{detail} -> #{params[:detail]}" if receiver && detail && params[:detail] && !detail.include?(" -> ")
      item = detail ? params.merge(detail: detail) : params
      return item unless described.documentation

      item.merge(documentation: { kind: @markdown_documentation ? "markdown" : "plaintext", value: described.documentation })
    rescue StandardError => e
      @logger.error("failed to resolve completion item: #{e.class}: #{e.message}")
      params
    end

    def respond(id, result)
      @writer.write_message(jsonrpc: JSONRPC_VERSION, id: id, result: result)
    end

    def respond_error(id, code:, message:)
      @writer.write_message(jsonrpc: JSONRPC_VERSION, id: id, error: { code: code, message: message })
    end
  end
end
