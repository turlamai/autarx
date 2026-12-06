#lang racket/base
(require rackunit json racket/file racket/port racket/string
         (prefix-in mcp: "../autarx/mcp.rkt"))

(define workspace (make-temporary-file "autarx-mcp-~a" 'directory))
(dynamic-wind
 void
 (lambda ()
   (make-directory (build-path workspace ".autarx"))
   (define args (hasheq 'workspace (path->string workspace)))
   (define (request id method [params (hasheq)])
     (hasheq 'jsonrpc "2.0" 'id id 'method method 'params params))
   (define (call id name)
     (request id "tools/call" (hasheq 'name name 'arguments args)))
   (define requests
     (list (call 1 "inspect")
           (request 2 "initialize"
                    (hasheq 'protocolVersion "2024-11-05" 'capabilities (hasheq)
                            'clientInfo (hasheq 'name "contract-test" 'version "1")))
           (hasheq 'jsonrpc "2.0" 'method "notifications/initialized")
           (request 3 "tools/list")
           (call 4 "inspect")
           (call 5 "unknown-tool")))
   (define output (open-output-string))
   (parameterize ([current-input-port
                   (open-input-string
                    (string-join (map jsexpr->string requests) "\n"))]
                  [current-output-port output])
     (mcp:serve "test"))
   (define replies
     (for/list ([line (in-lines (open-input-string (get-output-string output)))])
       (string->jsexpr line)))
   (check-equal? (map (lambda (r) (hash-ref r 'id)) replies) '(1 2 3 4 5))
   (check-equal? (hash-ref (hash-ref (car replies) 'error) 'code) -32000)
   (define tools (hash-ref (hash-ref (list-ref replies 2) 'result) 'tools))
   (check-equal? (length tools) 12)
   (check-not-false (member "patch_apply" (map (lambda (t) (hash-ref t 'name)) tools)))
   (define inspect (hash-ref (list-ref replies 3) 'result))
   (check-false (hash-ref inspect 'isError))
   (check-true (hash? (string->jsexpr (hash-ref (car (hash-ref inspect 'content)) 'text))))
   (check-equal? (hash-ref (hash-ref (list-ref replies 4) 'error) 'code) -32602)
   ;; Existing audit format may contain pretty-printed multi-line JSON.
   ;; Read whole JSON values, rather than assuming one physical line.
   (define audit
     (call-with-input-file (build-path workspace ".autarx" "audit.jsonl")
       (lambda (in)
         (let loop ([entries '()])
           (define v (read-json in))
           (if (eof-object? v) (reverse entries) (loop (cons v entries)))))))
   (check-equal? (map (lambda (v) (hash-ref v 'tool)) audit) '("inspect" "unknown-tool"))
   (check-equal? (map (lambda (v) (hash-ref (hash-ref v 'arguments) 'workspace)) audit)
                 (list (path->string workspace) (path->string workspace))))
 (lambda () (delete-directory/files workspace)))
