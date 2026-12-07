#lang racket/base
;; Read-only workbench carrier; patch mutation stays outside this slice.
(require glaze/app glaze/api glaze/api-macros glaze/types glaze/events
         racket/runtime-path "../racket/autarx/domain.rkt")
(provide api bus)
(define bus (make-event-bus))
(define lock (make-semaphore 1))
(define (with-workspace thunk)
  (call-with-semaphore lock
    (lambda ()
      (parameterize ([current-progress-sink
                      (lambda (message) (bus-broadcast! bus 'progress message))])
        (thunk)))))
(define-api-routes api
  [(POST "api/health" #:returns GValue)
   (health) (hasheq 'ok #t 'carrier "glaze")]
  [(POST "api/workspace/open" #:returns GValue)
   (openWorkspace [path GString])
   (with-workspace (lambda () (domain:open_workspace path)
                              (domain:workspace-overview-json)))]
  [(POST "api/workspace/overview" #:returns GValue)
   (overview) (with-workspace domain:workspace-overview-json)]
  [(POST "api/objects/find" #:returns GValue)
   (findObjects [pattern GString])
   (with-workspace (lambda () (domain:find-objects-json pattern)))]
  [(POST "api/objects/list" #:returns GValue)
   (listObjects [kind GString])
   (with-workspace (lambda () (domain:list-objects-json kind)))]
  [(POST "api/objects/references" #:returns GValue)
   (objectReferences [nameOrPath GString])
   (with-workspace (lambda () (domain:object-references-json nameOrPath)))]
  [(POST "api/workspace/unresolved-references" #:returns GValue)
   (unresolvedReferences)
   (with-workspace domain:unresolved-references-json)]
  [(POST "api/workspace/diff" #:returns GValue)
   (diffWorkspaces [before GString] [after GString])
   (with-workspace (lambda () (domain:diff-workspaces-json before after)))]
  [(POST "api/objects/trace" #:returns GValue)
   (traceObject [nameOrPath GString] [depth GInt64])
   (with-workspace (lambda () (domain:trace-json nameOrPath depth)))]
  [(POST "api/workspace/impact" #:returns GValue)
   (impactWorkspace [before GString] [after GString] [ecuName GString])
   (with-workspace (lambda () (domain:impact-json before after ecuName)))]
  [(POST "api/workspace/close" #:returns GBool)
   (closeWorkspace) (with-workspace domain:close_workspace)]
  [(POST "api/workspace/validate" #:returns GValue)
   (validateWorkspace) (with-workspace domain:validate_workspace)])
(define-runtime-path public-dir "web")
(module+ main
  (define-values (_kind stop)
    (run-app #:public-dir public-dir #:api api #:events bus
             #:transport 'native #:app-id "autarx" #:title "Autarx"
             #:width 1280 #:height 850))
  (stop))
