#lang racket/base
;; Exercise the real Glaze read-only workbench against checked-in synthetic
;; ARXML deliveries. No vendor tools, production data or patch writes.
(require rackunit json net/http-client racket/file racket/port racket/string
         racket/runtime-path "../host/main.rkt" glaze/server)
(define-runtime-path delivery "../shared/fixtures/OemDelivery")
(define-runtime-path before "../shared/fixtures/DiffBefore")
(define-runtime-path after "../shared/fixtures/DiffAfter")
(module+ test
  (define root (make-temporary-file "autarx-http-~a" 'directory))
  (define token "autarx-local-test-token")
  (define (start)
    (let loop ([attempt 0])
      (with-handlers ([exn:fail:network?
                       (lambda (e) (if (< attempt 40) (loop (add1 attempt)) (raise e)))])
        (start-server #:port (+ 20000 (random 45000)) #:public-dir root
                      #:api api #:events bus #:api-token token))))
  (dynamic-wind
    void
    (lambda ()
      (define-values (port shutdown) (start))
      (define (call method path [data #f] #:authorized? [authorized? #t])
        (define headers
          (append (if authorized? (list (string-append "X-Glaze-Token: " token)) '())
                  (if data '("Content-Type: application/json") '())))
        (define-values (status _headers in)
          (if data
              (http-sendrecv "127.0.0.1" path #:port port #:method method
                             #:headers headers #:data (jsexpr->string data))
              (http-sendrecv "127.0.0.1" path #:port port #:method method #:headers headers)))
        (values (bytes->string/utf-8 status)
                (dynamic-wind void (lambda () (port->string in)) (lambda () (close-input-port in)))))
      (define (ok? status) (string-contains? status " 200 "))
      (define (post path [data (hasheq)])
        (define-values (status body) (call "POST" path data))
        (check-true (ok? status) status)
        (string->jsexpr body))
      (dynamic-wind
        void
        (lambda ()
          (define-values (client-status client) (call "GET" "/glaze/api.js" #:authorized? #f))
          (check-true (ok? client-status))
          (for ([name '("workspaceOpen" "workspaceOverview" "objectsFind" "objectsList"
                        "objectsReferences" "workspaceUnresolvedReferences" "workspaceDiff"
                        "objectsTrace" "workspaceImpact" "workspaceClose" "workspaceValidate")])
            (check-true (string-contains? client name)))
          (define workspace (hasheq 'path (path->string delivery)))
          (define-values (denied _) (call "POST" "/api/workspace/open" workspace #:authorized? #f))
          (check-false (ok? denied))
          (check-equal? (hash-ref (post "/api/health") 'carrier) "glaze")
          (define opened (post "/api/workspace/open" workspace))
          (check-true (positive? (hash-ref opened 'fileCount)))
          (check-true (positive? (hash-ref opened 'identifiableCount)))
          (check-equal? (post "/api/workspace/overview") opened)
          (define objects (post "/api/objects/list" (hasheq 'kind "all")))
          (check-true (pair? objects))
          (define object-path (hash-ref (car objects) 'absolutePath))
          (define query (hasheq 'nameOrPath object-path))
          (define refs (post "/api/objects/references" query))
          (check-equal? (hash-ref refs 'status) "found")
          (check-true (list? (hash-ref refs 'references)))
          (define traced (post "/api/objects/trace" (hash-set query 'depth 0)))
          (check-equal? (hash-ref traced 'status) "found")
          (check-equal? (hash-ref traced 'root) object-path)
          (check-equal? (hash-ref traced 'maxDepth) 0)
          (define missing (post "/api/objects/references"
                                (hasheq 'nameOrPath "/__autarx_missing_fixture__")))
          (check-equal? (hash-ref missing 'status) "not-found")
          (check-equal? (hash-ref missing 'references) '())
          (define unresolved (post "/api/workspace/unresolved-references"))
          (check-true (pair? unresolved))
          (check-true (andmap (lambda (r) (not (hash-ref r 'resolved))) unresolved))
          (define diff (post "/api/workspace/diff"
                             (hasheq 'before (path->string before) 'after (path->string after))))
          (check-false (hash-ref diff 'identical))
          (check-true (pair? (hash-ref diff 'objectChanges)))
          (define-values (bad _bad) (call "POST" "/api/objects/trace"
                                         (hash-set query 'depth "bad")))
          (check-false (ok? bad))
          (check-equal? (post "/api/workspace/overview") opened)
          (check-true (post "/api/workspace/close")))
        (lambda () (shutdown))))
    (lambda () (delete-directory/files root))))
