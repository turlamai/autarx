#lang racket/base

;; Rivet backend entry — the GUI host's data channel. This surface is the
;; R7 addition (the CLI/MCP link the domain core directly); it exposes the
;; read-heavy queries the workbench renders plus the reviewed patch flow.

(require racket/string
         "app-update.rkt"
         "index.rkt"
         "classify.rkt"
         "diff.rkt"
         "impact.rkt"
         "comm.rkt"
         "validate.rkt"
         "patch.rkt"
         "ecuc.rkt"
         "arxml.rkt"
         "rivet-schema.rkt")

(provide current-progress-sink
         domain:workspace-overview-json
         domain:find-objects-json
         domain:list-objects-json
         domain:object-references-json
         domain:unresolved-references-json
         domain:diff-workspaces-json
         domain:trace-json
         domain:impact-json
         domain:open_workspace
         domain:close_workspace
         domain:workspace_summary
         domain:find_objects
         domain:list_objects
         domain:get_refs
         domain:trace_from
         domain:list_ecus
         domain:unresolved_references
         domain:diff_workspaces
         domain:impact_for_ecu
         domain:communication
         domain:validate_workspace
         domain:patch_plan
         domain:patch_apply
         domain:check_updates
         domain:start_download
         domain:update_state)

(define current-index (box #f))

;; long-operation progress: the first consumer of the rivet progress event
;; (workspace indexing on large deliveries is a seconds-scale operation)
(define current-progress-sink (make-parameter void))
(define (progress message) ((current-progress-sink) message))

(define (require-index)
  (or (unbox current-index)
      (error 'autarx "workspace is not open")))

(define (kind-string kind) (hash-ref kind->json kind))

(define (domain:open_workspace path)
  (progress "indexing 0%")
  (define index (build-workspace-index path))
  (set-box! current-index index)
  (progress "indexing 100%")
  (summary->dto index))

(define (domain:close_workspace)
  (set-box! current-index #f)
  #t)

(define (domain:workspace_summary)
  (summary->dto (require-index)))

(define (domain:find_objects pattern)
  (objects->dtos (find-by-name (require-index) pattern)))

(define (domain:list_objects kind)
  (define index (require-index))
  (define wanted
    (for/list ([(k _) (in-hash kind->json)]) k))
  (define keep
    (if (string=? kind "all")
        (λ (o) #t)
        (λ (o) (string=? (kind-string (semantic-object-kind o)) kind))))
  (objects->dtos
   (filter keep (workspace-index-objects index))))

(define (domain:get_refs name-or-path)
  (define index (require-index))
  (define resolution (resolve-object index name-or-path))
  (case (resolution-status resolution)
    [(found)
     (define path (semantic-object-absolute-path (resolution-object resolution)))
     (append (map reference->dto (outgoing-of index path))
             (map reference->dto (incoming-of index path)))]
    [else '()]))

(define (domain:trace_from name-or-path depth)
  (define index (require-index))
  (define resolution (resolve-object index name-or-path))
  (case (resolution-status resolution)
    [(found)
     (define path (semantic-object-absolute-path (resolution-object resolution)))
     (define result (trace index path 'both depth))
     (trace->dto result)]
    [else (trace-result->empty name-or-path depth)]))

(define (domain:list_ecus)
  (define index (require-index))
  (objects->dtos
   (filter (λ (o) (eq? (semantic-object-kind o) 'ecu))
           (workspace-index-objects index))))

(define (domain:unresolved_references)
  (map reference->dto
       (filter (compose not arx-reference-resolved)
               (workspace-index-references (require-index)))))

(define (compare-deliveries before after)
  (progress "diffing 0%")
  (define d
    (compare-workspaces (build-workspace-index before)
                        (build-workspace-index after)))
  (progress "diffing 100%")
  d)

(define (domain:diff_workspaces before after)
  (diff->dto (compare-deliveries before after)))

(define (domain:diff-workspaces-json before after)
  (define d (compare-deliveries before after))
  (hasheq 'identical (workspace-diff-empty? d)
          'objectChanges
          (for/list ([c (in-list (workspace-diff-objects d))])
            (hasheq 'changeType
                    (case (object-change-change-type c)
                      [(added) "added"] [(removed) "removed"] [else "modified"])
                    'shortName (object-change-short-name c)
                    'semanticKind (kind-string (object-change-kind c))
                    'absolutePath (object-change-absolute-path c)
                    'detail (format "~a" (or (object-change-element-type c) "?"))))
          'referenceChangeCount (length (workspace-diff-references d))))

(define (compute-impact before after ecu-name)
  (define before-idx (build-workspace-index before))
  (define after-idx (build-workspace-index after))
  (define after-r (resolve-object after-idx ecu-name))
  (define before-r (resolve-object before-idx ecu-name))
  (define ecu-object
    (cond
      [(eq? (resolution-status after-r) 'found) (resolution-object after-r)]
      [(eq? (resolution-status before-r) 'found) (resolution-object before-r)]
      [else (error 'impact_for_ecu
                   "no workspace object matches '~a' in either delivery"
                   ecu-name)]))
  (define report
    (analyze-impact before-idx after-idx
                    (semantic-object-absolute-path ecu-object)
                    (and (eq? (resolution-status after-r) 'not-found)
                         (eq? (resolution-status before-r) 'found))
                    (compare-workspaces before-idx after-idx #f)
                    #f))
  report)

(define (domain:impact_for_ecu before after ecu-name)
  (impact->dto (compute-impact before after ecu-name)))

(define (domain:impact-json before after ecu-name)
  (define r (compute-impact before after ecu-name))
  (hasheq 'ecuPath (impact-report-ecu-path r)
          'ecuRemoved (impact-report-ecu-removed r)
          'closureSize (impact-report-closure-size r)
          'relevantCount (impact-report-relevant-count r)
          'unrelatedCount (impact-report-unrelated-count r)
          'breakingCount (impact-report-breaking-count r)
          'findings
          (for/list ([f (in-list (impact-report-findings r))])
            (hasheq 'rule (impact-finding-rule f)
                    'severity (symbol->string (impact-finding-severity f))
                    'objectPath (impact-finding-object-path f)
                    'detail (impact-finding-detail f)))))

(define (domain:communication)
  (comm->dto (build-communication (require-index))))

(define (domain:validate_workspace)
  ;; structural checks over every ECUC module in the open workspace
  (define index (require-index))
  (for/list ([d (in-list (workspace-index-documents index))])
    (define root (parse-arxml-file (workspace-document-file-path d)))
    (for/list ([diag (in-list (validate-modules (read-modules root)))])
      (format "~a ~a: ~a"
              (diagnostic-code diag)
              (diagnostic-path diag)
              (diagnostic-message diag)))))

;; reviewed patch flow: plan is read-only, apply keeps backups + history
(define (domain:patch_plan workspace ops-json)
  (define parsed (parse-patch-op-set ops-json))
  (unless (null? (cdr parsed))
    (error 'patch_plan "~a" (string-join (cdr parsed) "; ")))
  (define plan (plan-patch workspace (car parsed)))
  (unless (patch-plan-valid? plan)
    (error 'patch_plan "plan invalid — nothing would be written"))
  (diff->dto (patch-plan-diff plan)))

(define (domain:patch_apply workspace ops-json)
  (define parsed (parse-patch-op-set ops-json))
  (unless (null? (cdr parsed))
    (error 'patch_apply "~a" (string-join (cdr parsed) "; ")))
  (define plan (plan-patch workspace (car parsed)))
  (unless (patch-plan-valid? plan)
    (error 'patch_apply "plan invalid — nothing was written"))
  (apply-patch workspace plan (patch-plan-temp-workspace plan))
  (diff->dto (patch-plan-diff plan)))

;; ------------------------------------------------------------ online update
;; The taskly family shape: this backend verifies and downloads the signed
;; workbench artifact (update-app-manifest.json); the Windows host owns
;; installation and the silent 4-hour throttle.

(define (update-check->record result)
  (define (opt key) (nullable (hash-ref result key #f)))
  (UpdateCheck
   (hash-ref result 'status "error")
   (opt 'message)
   (hash-ref result 'currentVersion (workbench-version))
   (opt 'availableVersion)
   (opt 'build)
   (opt 'publishedAt)
   (opt 'installer)
   (opt 'sizeBytes)))

;; Never raises: network/manifest failures surface as status "error" so a
;; headless check can't take the host down with it.
(define (domain:check_updates)
  (with-handlers
      ([exn:fail?
        (lambda (e)
          ;; the error arm already IS the failure path — if even the
          ;; version lookup raises here, report an empty current version
          ;; rather than letting a second error escape the handler
          (UpdateCheck "error" (nullable (exn-message e))
                       (or (with-handlers ([exn:fail? (lambda (_) #f)])
                             (workbench-version))
                           "")
                       (void) (void) (void) (void) (void)))])
    (update-check->record (perform-check!))))

;; Runs on a backend worker thread; the host follows progress via
;; update_state. Never raises: failures surface through the state's phase.
(define (domain:start_download)
  (with-handlers
      ([exn:fail? (lambda (e) (set-update-error! (exn-message e)))])
    (start-download!))
  (void))

(define (domain:update_state)
  (define s (update-state-snapshot))
  (UpdateState
   (hash-ref s 'phase "idle")
   (hash-ref s 'percent 0)
   (nullable (hash-ref s 'message #f))
   (nullable (hash-ref s 'downloadedPath #f))
   (nullable (hash-ref s 'availableVersion #f))))

;; ---------------------------------------------------------------- mapping

(define (summary->dto index)
  (define s (summarize index))
  (WorkspaceSummary
   (workspace-index-source-path index)
   (workspace-summary-file-count s)
   (workspace-summary-identifiable-count s)
   (workspace-summary-package-count s)
   (workspace-summary-reference-count s)
   (workspace-summary-unresolved-reference-count s)
   (workspace-summary-duplicate-path-count s)
   (workspace-summary-file-error-count s)
   (workspace-summary-autosar-release s)
   (workspace-summary-mixed-schema s)))

(define (object->dto o)
  (define index (require-index))
  (SemanticObjectDto
   (semantic-object-short-name o)
   (semantic-object-element-type o)
   (kind-string (semantic-object-kind o))
   (semantic-object-absolute-path o)
   (semantic-object-source-file o)
   (count-where (λ (r) (and (string=? (arx-reference-source-path r)
                                      (semantic-object-absolute-path o))
                            (not (arx-reference-resolved r))))
                (workspace-index-references index))))

(define (objects->dtos objs) (map object->dto objs))

(define (reference->dto r)
  (ReferenceDto
   (arx-reference-kind r)
   (arx-reference-source-path r)
   (arx-reference-source-element-path r)
   (arx-reference-target-path r)
   (arx-reference-resolved r)))

(define (trace->dto result)
  (TraceDto
   (trace-result-root result)
   (trace-result-max-depth result)
   (map trace-node-path (trace-result-nodes result))
   (map (λ (e)
          (ReferenceDto
           (trace-edge-kind e)
           (trace-edge-source-path e)
           (trace-edge-source-path e)
           (trace-edge-target-path e)
           #t))
        (trace-result-edges result))))

(define (trace-result->empty root depth)
  (TraceDto root depth '() '()))

(define (change->dto c)
  (ObjectChangeDto
   (case (object-change-change-type c)
     [(added) "added"] [(removed) "removed"] [else "modified"])
   (object-change-short-name c)
   (kind-string (object-change-kind c))
   (object-change-absolute-path c)
   (format "~a" (or (object-change-element-type c) "?"))))

(define (diff->dto d)
  (DiffDto
   (workspace-diff-empty? d)
   (map change->dto (workspace-diff-objects d))
   (length (workspace-diff-references d))))

(define (impact->dto report)
  (DiffDto
   (= (impact-report-relevant-count report) 0)
   (map (λ (f)
          (ObjectChangeDto
           (if (eq? (impact-finding-severity f) 'breaking)
               "breaking" "info")
           (impact-finding-rule f)
           (impact-finding-object-path f)
           (impact-finding-detail f)
           ""))
        (impact-report-findings report))
   (impact-report-relevant-count report)))

(define (comm->dto m)
  (CommunicationDto
   (map (λ (c)
          (ClusterDto
           (cluster-projection-cluster-path c)
           (cluster-projection-connected-ecus c)
           (cluster-projection-frame-paths c)))
        (communication-model-clusters m))
   (communication-model-orphan-frames m)
   (communication-model-orphan-pdus m)
   (communication-model-orphan-signals m)))

(define (count-where pred lst)
  (for/sum ([x (in-list lst)] #:when (pred x)) 1))


;; JSON projection independent of the legacy DTO representation.
(define (domain:workspace-overview-json)
  (define index (require-index))
  (define s (summarize index))
  (hasheq 'sourcePath (workspace-index-source-path index)
          'fileCount (workspace-summary-file-count s)
          'identifiableCount (workspace-summary-identifiable-count s)
          'packageCount (workspace-summary-package-count s)
          'referenceCount (workspace-summary-reference-count s)
          'unresolvedCount (workspace-summary-unresolved-reference-count s)
          'duplicateCount (workspace-summary-duplicate-path-count s)
          'fileErrorCount (workspace-summary-file-error-count s)
          'autosarRelease (or (workspace-summary-autosar-release s) 'null)
          'mixedSchema (workspace-summary-mixed-schema s)))

;; Glaze projections use semantic objects directly, not Rivet records.
(define (object->json o)
  (hasheq 'shortName (semantic-object-short-name o)
          'elementType (semantic-object-element-type o)
          'semanticKind (kind-string (semantic-object-kind o))
          'absolutePath (semantic-object-absolute-path o)
          'sourceFile (semantic-object-source-file o)))

(define (domain:find-objects-json pattern)
  (map object->json (find-by-name (require-index) pattern)))

(define (domain:list-objects-json kind)
  (for/list ([o (in-list (workspace-index-objects (require-index)))]
             #:when (or (string=? kind "all")
                        (string=? kind (kind-string (semantic-object-kind o)))))
    (object->json o)))

;; Preserve incoming/outgoing reference semantics without legacy DTOs.
(define (reference->json r)
  (hasheq 'kind (arx-reference-kind r)
          'sourcePath (arx-reference-source-path r)
          'sourceElementPath (arx-reference-source-element-path r)
          'targetPath (arx-reference-target-path r)
          'resolved (arx-reference-resolved r)))

(define (domain:object-references-json name-or-path)
  (define index (require-index))
  (define resolution (resolve-object index name-or-path))
  (define status (resolution-status resolution))
  (hasheq 'status (symbol->string status)
          'references
          (if (eq? status 'found)
              (let ([path (semantic-object-absolute-path
                           (resolution-object resolution))])
                (map reference->json
                     (append (outgoing-of index path)
                             (incoming-of index path))))
              '())))

(define (domain:unresolved-references-json)
  (for/list ([r (in-list (workspace-index-references (require-index)))]
             #:unless (arx-reference-resolved r))
    (reference->json r)))


;; Preserve ambiguous versus missing roots, and report actual BFS depths.
(define (domain:trace-json name-or-path depth)
  (unless (and (exact-integer? depth) (<= 0 depth 32))
    (raise-argument-error 'trace-json "integer in 0..32" depth))
  (define index (require-index))
  (define r (resolve-object index name-or-path))
  (define status (resolution-status r))
  (define root (if (eq? status 'found)
                   (semantic-object-absolute-path (resolution-object r))
                   name-or-path))
  (define result (and (eq? status 'found) (trace index root 'both depth)))
  (hasheq 'status (symbol->string status)
          'root root
          'maxDepth depth
          'nodes (if result
                     (for/list ([n (in-list (trace-result-nodes result))])
                       (hasheq 'path (trace-node-path n) 'depth (trace-node-depth n)))
                     '())
          'edges (if result
                     (for/list ([e (in-list (trace-result-edges result))])
                       (hasheq 'sourcePath (trace-edge-source-path e)
                               'targetPath (trace-edge-target-path e)
                               'kind (trace-edge-kind e)
                               'depth (trace-edge-depth e)))
                     '())))
