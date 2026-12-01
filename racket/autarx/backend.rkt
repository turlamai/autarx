#lang racket/base
;; Legacy transport adapter. The workspace session is owned by domain.rkt.
(require rivet/backend "domain.rkt" "rivet-schema.rkt")
(provide start start-stdio)
(define-event progress)
(define-rpc (open_workspace [path : String] : WorkspaceSummary)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:open_workspace path)))

(define-rpc (close_workspace : Bool)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:close_workspace)))

(define-rpc (workspace_summary : WorkspaceSummary)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:workspace_summary)))

(define-rpc (find_objects [pattern : String] : (List SemanticObjectDto))
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:find_objects pattern)))

(define-rpc (list_objects [kind : String] : (List SemanticObjectDto))
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:list_objects kind)))

(define-rpc (get_refs [name-or-path : String] : (List ReferenceDto))
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:get_refs name-or-path)))

(define-rpc (trace_from [name-or-path : String]
                        [depth : Int64] : TraceDto)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:trace_from name-or-path depth)))

(define-rpc (list_ecus : (List SemanticObjectDto))
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:list_ecus)))

(define-rpc (unresolved_references : (List ReferenceDto))
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:unresolved_references)))

(define-rpc (diff_workspaces [before : String]
                             [after : String] : DiffDto)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:diff_workspaces before after)))

(define-rpc (impact_for_ecu [before : String]
                            [after : String]
                            [ecu-name : String] : DiffDto)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:impact_for_ecu before after ecu-name)))

(define-rpc (communication : CommunicationDto)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:communication)))

(define-rpc (validate_workspace : (List String))
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:validate_workspace)))

(define-rpc (patch_plan [workspace : String]
                        [ops-json : String] : DiffDto)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:patch_plan workspace ops-json)))

(define-rpc (patch_apply [workspace : String]
                         [ops-json : String] : DiffDto)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:patch_apply workspace ops-json)))

(define-rpc (check_updates : UpdateCheck)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:check_updates)))

(define-rpc (start_download : Void)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:start_download)))

(define-rpc (update_state : UpdateState)
  (parameterize ([current-progress-sink (lambda (message) (progress message))])
    (domain:update_state)))
(define (start in-fd out-fd) (serve-fds in-fd out-fd))
(define (start-stdio) (serve (current-input-port) (current-output-port)))
(module+ main (start-stdio))
