;;;; src/cst.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Eclector CST engine for structural source editing and the collapsed-view
;;;; reader.  Produces CST-NODE values carrying byte offsets, 1-based line
;;;; numbers, and the read value so that downstream tools can locate, render,
;;;; and patch top-level forms without losing comment positions.
;;;;
;;;; A #. form reads as a READ-TIME-EVAL object holding its unevaluated
;;;; expression.  Nothing is evaluated at read time, and *READ-EVAL* stays NIL.
;;;;
;;;; Shared across lisp-read-file (collapsed view), lisp-edit-form (structural
;;;; editor), and clgrep (structural search).
;;;;
;;;; Fresh AGPL write adapting patterns from cl-mcp/src/cst.lisp (MIT).

(defpackage #:dsmr-mcp/src/cst
  (:use #:cl)
  (:import-from #:eclector.parse-result
                #:parse-result-client
                #:make-expression-result
                #:make-skipped-input-result)
  (:import-from #:cl-ppcre
                #:regex-replace-all)
  (:import-from #:dsmr-mcp/src/package-context
                #:call-with-lenient-packages
                #:call-with-file-package-context)
  (:import-from #:dsmr-mcp/src/read-time-eval
                #:inert-feature-client
                #:inert-readtable
                #:inert-eclector-readtable)
  (:export #:cst-node
           #:cst-node-kind
           #:cst-node-value
           #:cst-node-children
           #:cst-node-start
           #:cst-node-end
           #:cst-node-start-line
           #:cst-node-end-line
           #:parse-stop
           #:parse-stop-offset
           #:parse-stop-line
           #:parse-stop-column
           #:parse-stop-reason
           #:foreign-syntax
           #:foreign-syntax-sub-char
           #:foreign-syntax-object
           #:foreign-syntax-text
           #:foreign-syntax-line
           #:parse-stop-summary
           #:describe-parse-stop
           #:reader-note
           #:parse-top-level-forms))

(in-package #:dsmr-mcp/src/cst)

;;;; -------------------------------------------------------------------------
;;;; CST node structure
;;;; -------------------------------------------------------------------------

(defstruct cst-node
  "A node produced by parse-top-level-forms.
KIND is :EXPR for expression nodes, or :SKIPPED for input the reader passed
over: a line comment, a block comment, or a form a false reader conditional
excluded.  There is no node for a #; datum comment, and none for anything below
one: the reader signals on it, so the parse ends there and reports how far it
covered through PARSE-TOP-LEVEL-FORMS' second value.
VALUE is the read Lisp value (:EXPR) or the skip reason keyword (:SKIPPED).
CHILDREN are child CST nodes from Eclector's orphan list.
START/END are 0-based byte offsets into the source text.
START-LINE/END-LINE are 1-based line numbers."
  kind
  value
  children
  (start 0 :type fixnum)
  (end 0 :type fixnum)
  (start-line 1 :type fixnum)
  (end-line 1 :type fixnum))

;;;; -------------------------------------------------------------------------
;;;; Line table -- character offset to 1-based line number
;;;; -------------------------------------------------------------------------

(declaim (type (simple-array fixnum (*)) *line-table*))
(defvar *line-table* (make-array 1 :element-type 'fixnum :initial-element 1)
  "Dynamically bound by parse-top-level-forms.
Maps character positions in the source text to 1-based line numbers.")

(defun build-line-table (text)
  "Return a fixnum array mapping each character offset in TEXT to a 1-based
line number.  The array has length (1+ (length TEXT)) so the final position
past EOF maps to the last line."
  (let* ((len (length text))
         (table (make-array (1+ len) :element-type 'fixnum))
         (line 1))
    (loop for i fixnum from 0 below len
          for ch = (char text i) do
            (setf (aref table i) line)
            (when (char= ch #\Newline)
              (incf line)))
    (setf (aref table len) line)
    table))

(defun %pos->line (pos)
  "Convert a 0-based character offset to a 1-based line number via *LINE-TABLE*."
  (aref *line-table* (min pos (1- (length *line-table*)))))

(defvar *source-text* ""
  "The text being parsed.  Bound by parse-top-level-forms.")

;;;; -------------------------------------------------------------------------
;;;; Eclector make-skipped-input-result arity guard
;;;;
;;;; Eclector <= 0.10: (client stream reason source)           -- 4 args
;;;; Eclector >= 0.11: (client stream reason children source)  -- 5 args
;;;; Our checkout is 0.12.0 (5-arg), but we guard for deployment safety.
;;;;
;;;; Feature keyword: :DSMR-MCP-ECLECTOR-5-ARG-SKIPPED
;;;; Deliberately distinct from cl-mcp's :CL-MCP-ECLECTOR-SKIPPED-HAS-CHILDREN
;;;; so both systems can coexist in one image without feature-flag collision.
;;;; -------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (let* ((gf (fdefinition 'make-skipped-input-result))
         (ll (#+sbcl sb-mop:generic-function-lambda-list
              #+ccl ccl:generic-function-lambda-list
              #+(or ecl clasp) clos:generic-function-lambda-list
              #-(or sbcl ccl ecl clasp) closer-mop:generic-function-lambda-list
              gf))
         (required (loop for p in ll
                         until (and (symbolp p) (member p lambda-list-keywords))
                         count 1)))
    (cond
      ((= required 5)
       (pushnew :dsmr-mcp-eclector-5-arg-skipped *features*))
      ((= required 4)
       (setf *features* (remove :dsmr-mcp-eclector-5-arg-skipped *features*)))
      (t
       (warn "Unexpected arity ~D for ECLECTOR.PARSE-RESULT:MAKE-SKIPPED-INPUT-RESULT; ~
              expected 4 or 5 required arguments." required)))))

;;;; -------------------------------------------------------------------------
;;;; Eclector parse-result-client methods
;;;; The eval-when ensures the methods are defined at compile time so the
;;;; reader conditionals for make-skipped-input-result resolve before the
;;;; methods are emitted to the FASL.
;;;; -------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defmethod make-expression-result ((client parse-result-client)
                                     result children source)
    (declare (ignore client))
    (destructuring-bind (start . end) source
      (make-cst-node :kind :expr
                     :value result
                     :children children
                     :start start
                     :end end
                     :start-line (%pos->line start)
                     :end-line (%pos->line end)))))

#+dsmr-mcp-eclector-5-arg-skipped
(defmethod make-skipped-input-result ((client parse-result-client)
                                      stream reason children source)
  (declare (ignore client stream children))
  (destructuring-bind (start . end) source
    (make-cst-node :kind :skipped
                   :value reason
                   :children nil
                   :start start
                   :end end
                   :start-line (%pos->line start)
                   :end-line (%pos->line end))))

#-dsmr-mcp-eclector-5-arg-skipped
(defmethod make-skipped-input-result ((client parse-result-client)
                                      stream reason source)
  (declare (ignore client stream))
  (destructuring-bind (start . end) source
    (make-cst-node :kind :skipped
                   :value reason
                   :children nil
                   :start start
                   :end end
                   :start-line (%pos->line start)
                   :end-line (%pos->line end))))

;;;; -------------------------------------------------------------------------
;;;; Custom readtable fallback
;;;; -------------------------------------------------------------------------

(defun %in-readtable-form-p (form)
  "Return the readtable designator when FORM is (IN-READTABLE ...), else NIL."
  (and (consp form)
       (let ((head (car form)))
         (and (symbolp head)
              (string= (symbol-name head) "IN-READTABLE")
              (consp (cdr form))
              (second form)))))

(defun %in-package-form-p (form)
  "Return the package designator string when FORM is (IN-PACKAGE ...), else NIL."
  (and (consp form)
       (let ((head (car form)))
         (and (symbolp head)
              (string= (symbol-name head) "IN-PACKAGE")
              (consp (cdr form))
              (let ((designator (second form)))
                (cond ((stringp designator) designator)
                      ((symbolp designator) (symbol-name designator))
                      (t nil)))))))

(defun %try-switch-readtable (designator)
  "Locate a named readtable for DESIGNATOR via named-readtables, or return NIL."
  (let ((pkg (or (find-package :named-readtables)
                 (find-package :editor-hints.named-readtables))))
    (when pkg
      (let ((find-fn (find-symbol "FIND-READTABLE" pkg)))
        (when (and find-fn (fboundp find-fn))
          (funcall find-fn designator))))))

(defun %coverage-end (nodes)
  "Return the offset past the last text any node of NODES covers, 0 for none.

NODES may be in any order, so the answer is the largest end offset in the list
rather than the end of its last element.  Orphaned skipped input is pushed onto
the accumulator as it arrives and does not always land in source order."
  (if nodes
      (reduce #'max nodes :key #'cst-node-end)
      0))

;;;; -------------------------------------------------------------------------
;;;; Where and why a parse stopped
;;;; -------------------------------------------------------------------------

(defstruct parse-stop
  "The place where the reader gave up, and its reason.
OFFSET is a 0-based character offset; LINE and COLUMN are 1-based.
COVERED-LINE is the last line the returned nodes account for, 0 for none.
REASON is the reader's message on one line, without a final full stop."
  (offset 0 :type fixnum)
  (line 1 :type fixnum)
  (column 1 :type fixnum)
  (covered-line 0 :type fixnum)
  (reason "" :type string))

(defun %condition-reason (condition)
  "Return the message of reader CONDITION on one line, without a final full stop.
The standard reader's own report names the stream, and with it the text of the
file, so its message is taken without that part."
  (let* ((*print-pretty* nil)
         (message
           (cond ((typep condition 'eclector.base:stream-position-reader-error)
                  (princ-to-string condition))
                 ((typep condition 'end-of-file)
                  "end of file inside a form")
                 ((typep condition 'simple-condition)
                  (apply #'format nil
                         (simple-condition-format-control condition)
                         (simple-condition-format-arguments condition)))
                 (t (princ-to-string condition)))))
    (string-right-trim " ." (regex-replace-all "\\s+" message " "))))

(defun %make-stop (condition stream covered)
  "Return the PARSE-STOP for reader CONDITION signalled while reading STREAM.
COVERED is the offset the parsed nodes reach.  Eclector's conditions carry
their own position; for any other, the position of STREAM is used."
  (let* ((position (if (typep condition 'eclector.base:stream-position-reader-error)
                       (+ (eclector.base:stream-position condition)
                          (eclector.base:position-offset condition))
                       (file-position stream)))
         (offset (max 0 (min position (length *source-text*))))
         (line-start (position #\Newline *source-text* :end offset :from-end t)))
    (make-parse-stop :offset offset
                     :line (%pos->line offset)
                     :column (- offset (or line-start -1))
                     :covered-line (if (plusp covered) (%pos->line (1- covered)) 0)
                     :reason (%condition-reason condition))))

(defun parse-stop-summary (stop &optional within)
  "Return the line, the column, and the reason of STOP as one phrase.
WITHIN names the text the line and column count in, when it is not the file."
  (format nil "line ~D, column ~D~@[ of ~A~]: ~A"
          (parse-stop-line stop)
          (parse-stop-column stop)
          within
          (parse-stop-reason stop)))

(defun describe-parse-stop (stop &optional within)
  "Return sentences saying where and why STOP ended the parse, and what was missed.
WITHIN names the text the lines count in, when it is not the file."
  (format nil "The parse stopped at ~A. ~
~[No form was returned~:;No form after line ~:*~D was returned~]."
          (parse-stop-summary stop within)
          (parse-stop-covered-line stop)))

(defstruct foreign-syntax
  "The value an undefined # sub-character reads as.
SUB-CHAR is the character after #, OBJECT the string read after it, and TEXT the
source spelling of the whole.  START is the 0-based offset of the #, and LINE its
1-based line.  That the macro reads exactly one string is an assumption."
  (sub-char #\@ :type character :read-only t)
  (object nil :read-only t)
  (text "" :type string :read-only t)
  (start 0 :type fixnum :read-only t)
  (line 1 :type fixnum :read-only t))

(defmethod print-object ((object foreign-syntax) stream)
  "Write OBJECT as it is spelled in the source."
  (write-string (foreign-syntax-text object) stream)
  object)

(defvar *assumed-reads* '()
  "FOREIGN-SYNTAX objects read so far, newest first.  Bound by parse-top-level-forms.")

(defun reader-note (stop assumed-reads)
  "Return the text a caller shows about a parse, or NIL when there is nothing to say.
STOP is a PARSE-STOP or NIL.  ASSUMED-READS is a list of FOREIGN-SYNTAX objects,
named by sub-character and line."
  (let ((groups '()))
    (dolist (read assumed-reads)
      (let ((group (assoc (foreign-syntax-sub-char read) groups)))
        (if group
            (pushnew (foreign-syntax-line read) (cdr group))
            (push (list (foreign-syntax-sub-char read) (foreign-syntax-line read))
                  groups))))
    (when (or stop groups)
      (format nil "~@[~A~]~:[~; ~]~@[Undefined # syntax was assumed to take one string: ~
~{~A~^; ~}.~]"
              (and stop (describe-parse-stop stop))
              (and stop groups)
              (loop for (sub-char . lines) in (reverse groups)
                    collect (format nil "#~C on line~P ~{~D~^, ~}"
                                    sub-char (length lines) (reverse lines)))))))

(define-condition doubtful-syntax-error (eclector.base:stream-position-reader-error)
  ((reason :initarg :reason :reader doubtful-syntax-reason))
  (:report (lambda (condition stream)
             (write-string (doubtful-syntax-reason condition) stream)))
  (:documentation "Signalled where undefined # syntax leaves the end of a form in doubt.
As a reader error it stops the parse, and the form is not returned."))

(defun %check-assumed-string (stream sub-char start end)
  "Signal DOUBTFUL-SYNTAX-ERROR unless the string after # SUB-CHAR stands alone.
START is the offset of the #, which is the place reported, and END the offset just
past the string.  The string must end on the line it begins on, and only
whitespace, a closing parenthesis, a line comment, or the end of input may follow
it.  Anything else suggests that the macro reads something other than one string."
  (let* ((next (peek-char nil stream nil nil))
         (fault (cond ((find #\Newline *source-text* :start start :end end)
                       "spans lines")
                      ((not (or (null next)
                                (find next ");")
                                (eq (eclector.readtable:syntax-type
                                     eclector.reader:*readtable* next)
                                    :whitespace)))
                       "is followed by more text"))))
    (when fault
      (error 'doubtful-syntax-error
             :stream stream
             :stream-position start
             :reason (format nil "the string after undefined # syntax (#~C) ~A, so ~
where that syntax ends is not known"
                             sub-char fault)))))

(defun %line-like-code (start end)
  "Return the offset of a line in the source from START to END that begins as a form does.
Only lines below the first count.  Such a line has (, #, ', or ` as its first
character other than whitespace.  Return NIL when there is none."
  (loop for newline = (position #\Newline *source-text* :start start :end end)
          then (position #\Newline *source-text* :start (1+ newline) :end end)
        while newline
        do (let ((first (position-if-not
                         (lambda (char)
                           (member char '(#\Space #\Tab #\Newline #\Return #\Page)))
                         *source-text* :start (1+ newline) :end end)))
             (when (and first (find (char *source-text* first) "(#'`"))
               (return first)))))

(defun %code-line-in-token (node start)
  "Return the offset of a line like code inside a string or symbol of NODE, or NIL.
Only strings and symbols from offset START on count.  A form that a false reader
conditional skips has no nodes for its parts, so nothing is found inside one."
  (cond ((cst-node-children node)
         (some (lambda (child) (%code-line-in-token child start))
               (cst-node-children node)))
        ((and (eq (cst-node-kind node) :expr)
              (>= (cst-node-start node) start)
              (typep (cst-node-value node) '(or string symbol))
              ;; An empty list is the symbol NIL too.
              (char/= #\( (char *source-text* (cst-node-start node))))
         (%line-like-code (cst-node-start node) (cst-node-end node)))))

(defun %check-form-end (node stream)
  "Signal DOUBTFUL-SYNTAX-ERROR when undefined # syntax puts the end of NODE in doubt.
Such syntax can hold a quote or a bar of its own, and the reader then runs on
into the definitions below.  Two things below the first such syntax in NODE are
taken as signs of that: a line that begins with an opening parenthesis, and a
string or a |...| symbol with a line inside it that begins as a form does.  A
docstring can hold such a line in earnest, and its form is then refused too."
  (let ((read (find-if (lambda (read)
                         (and (<= (cst-node-start node) (foreign-syntax-start read))
                              (< (foreign-syntax-start read) (cst-node-end node))))
                       *assumed-reads*
                       :from-end t)))
    (when read
      (let* ((start (foreign-syntax-start read))
             (break (search (coerce '(#\Newline #\() 'string) *source-text*
                            :start2 start :end2 (cst-node-end node)))
             (code-line (and (not break) (%code-line-in-token node start)))
             (sign (cond (break
                          (format nil "line ~D inside it begins with an opening ~
parenthesis in column 1"
                                  (%pos->line (1+ break))))
                         (code-line
                          (format nil "line ~D, within a string or symbol inside it, ~
begins as a form does"
                                  (%pos->line code-line))))))
        (when sign
          (error 'doubtful-syntax-error
                 :stream stream
                 :stream-position start
                 :reason (format nil "this form holds undefined # syntax (#~C), and ~
~A, so where the form ends is not known"
                                 (foreign-syntax-sub-char read) sign)))))))

(defun %read-foreign-syntax (stream sub-char parameter)
  "Eclector dispatch entry for an undefined # sub-character.
Read the string after SUB-CHAR and return a FOREIGN-SYNTAX holding it.  Nothing is
evaluated.  Signal the reader's usual error for an undefined sub-character when no
string follows directly, and DOUBTFUL-SYNTAX-ERROR when the string spans lines or
more text follows it directly."
  (declare (ignore parameter))
  (let* ((client eclector.reader:*client*)
         (sub-char-end (eclector.base:source-position client stream)))
    (unless (eql #\" (peek-char nil stream nil nil))
      (eclector.base:%reader-error
       stream 'eclector.readtable:unknown-macro-sub-character
       :position-offset -1
       :dispatch-character #\#
       ;; The misspelled keyword is Eclector's.
       :sub-characater sub-char))
    (let* ((object (eclector.reader:read stream t nil t))
           (end (eclector.base:source-position client stream))
           ;; Only the digits of a numeric argument lie between # and SUB-CHAR.
           (start (position #\# *source-text* :end (1- sub-char-end) :from-end t))
           (foreign (make-foreign-syntax :sub-char sub-char
                                         :object object
                                         :text (subseq *source-text* start end)
                                         :start start
                                         :line (%pos->line start))))
      (%check-assumed-string stream sub-char start end)
      (push foreign *assumed-reads*)
      foreign)))

(defclass source-readtable (eclector.readtable.simple:readtable)
  ()
  (:documentation "Eclector readtable that reads undefined # sub-characters as FOREIGN-SYNTAX."))

(defmethod eclector.readtable:get-dispatch-macro-character :around
    ((readtable source-readtable) disp-char sub-char)
  "Return %READ-FOREIGN-SYNTAX for a # sub-character READTABLE has no entry for.
The characters the standard makes an error have entries, so they stay errors.
A character that delimits text of its own, such as a quote or a bracket, is
left undefined, since what follows it is not one string.  So is #;, which
comments out the object after it."
  (or (call-next-method)
      (and (char= disp-char #\#)
           (graphic-char-p sub-char)
           (not (find sub-char ";\"`,[]{}"))
           #'%read-foreign-syntax)))

(defun %read-remaining-with-cl-reader (stream nodes custom-readtable)
  "Read remaining forms from STREAM using the standard CL reader with CUSTOM-READTABLE.
Fallback path after an IN-READTABLE form is encountered.

Returns (values nodes unparsed-from stop).  UNPARSED-FROM is NIL when the reader
reached end of stream, and otherwise the offset past which the returned nodes
describe nothing: the read stopped there and everything below it is unaccounted
for.  STOP is then a PARSE-STOP saying where and why.

The read uses a copy of CUSTOM-READTABLE in which a #. form reads as a
READ-TIME-EVAL object; nothing is evaluated and CUSTOM-READTABLE is not
modified."
  (let ((*readtable* (inert-readtable custom-readtable))
        (*read-eval* nil))
    (loop
      (let ((start-pos (file-position stream)))
        (loop for ch = (peek-char nil stream nil :eof)
              while (and (characterp ch)
                         (member ch '(#\Space #\Tab #\Newline #\Return)))
              do (read-char stream))
        (setf start-pos (file-position stream))
        (let ((form (handler-case (read stream nil :eof)
                      (error (condition)
                        ;; Computed before the NREVERSE, which consumes NODES.
                        (let ((covered (%coverage-end nodes)))
                          (return (values (nreverse nodes) covered
                                          (%make-stop condition stream covered))))))))
          (when (eq form :eof)
            (return (values (nreverse nodes) nil)))
          (let* ((end-pos (file-position stream))
                 (node (make-cst-node :kind :expr
                                      :value form
                                      :children nil
                                      :start start-pos
                                      :end end-pos
                                      :start-line (%pos->line start-pos)
                                      :end-line (%pos->line end-pos))))
            (let ((pkg-name (%in-package-form-p form)))
              (when pkg-name
                (let ((pkg (find-package pkg-name)))
                  (when pkg
                    (setf *package* pkg)))))
            (push node nodes)))))))

;;;; -------------------------------------------------------------------------
;;;; Core parse loop
;;;; -------------------------------------------------------------------------

(defun %update-package-from-node (result)
  "If RESULT is an in-package CST node, update *PACKAGE* accordingly."
  (when (and (typep result 'cst-node)
             (eq (cst-node-kind result) :expr))
    (let ((pkg-name (%in-package-form-p (cst-node-value result))))
      (when pkg-name
        (let ((pkg (find-package pkg-name)))
          (when pkg
            (setf *package* pkg)))))))

(defun %check-in-readtable (result stream nodes)
  "If RESULT is an in-readtable CST node, switch to the CL reader.
Returns (values custom-rt-nodes t unparsed-from stop) when switching, and
(values nil nil nil nil) otherwise.  UNPARSED-FROM and STOP carry the standard
reader's own account of how far it got, since the switch hands the rest of the
file to it and the Eclector loop learns nothing more about that text."
  (when (and (typep result 'cst-node)
             (eq (cst-node-kind result) :expr))
    (let ((designator (%in-readtable-form-p (cst-node-value result))))
      (when designator
        (let ((custom-rt (%try-switch-readtable designator)))
          (when custom-rt
            (multiple-value-bind (rt-nodes unparsed-from stop)
                (%read-remaining-with-cl-reader stream nodes custom-rt)
              (return-from %check-in-readtable
                (values rt-nodes t unparsed-from stop))))))))
  (values nil nil nil nil))

(defclass source-client (inert-feature-client parse-result-client)
  ()
  (:documentation "Eclector client for source parsing: CST nodes, inert #. features."))

(defmethod eclector.reader:find-character ((client source-client) (designator string))
  "Look DESIGNATOR up among Eclector's character names, then the running Lisp's.
Return NIL when neither knows it, which stops the parse."
  (or (call-next-method)
      (name-char designator)))

(defun %eclector-parse-loop (text)
  "Inner Eclector parse loop.  *LINE-TABLE* and *PACKAGE* must be bound.

Returns (values nodes unparsed-from stop).  UNPARSED-FROM is NIL when the loop
reached end of input; when the reader could not get past something, it is the
offset past which the returned nodes describe nothing, and STOP is a PARSE-STOP
saying where the reader gave up and why.

That offset is the end of the text the nodes cover, not the position the reader
had consumed to when it gave up.  The two are not the same: the reader may have
eaten part of the input it then failed on, and that stretch produced no node,
so it is uncovered as surely as the text below it.  Reporting the reader's own
position would licence a claim about a span nothing ever examined.

A #. form reads as a READ-TIME-EVAL object through the Eclector readtable bound
here; nothing is evaluated, and *READ-EVAL* stays NIL.  A form guarded by a
feature expression holding #. reads as present.  An undefined # sub-character
with a string directly after it reads as a FOREIGN-SYNTAX object, and a form
whose end that leaves in doubt stops the parse before it."
  (let ((*readtable* (copy-readtable))
        (eclector.reader:*readtable* (eclector.readtable:copy-readtable-into
                                      (inert-eclector-readtable)
                                      (make-instance 'source-readtable)))
        (*read-eval* nil)
        (nodes '())
        (client (make-instance 'source-client)))
    (with-input-from-string (stream text)
      (handler-case
          (call-with-lenient-packages
           (lambda ()
             (loop
               (multiple-value-bind (result orphan-results)
                   (eclector.parse-result:read client stream nil :eof)
                 ;; A form a false reader conditional skips is an orphan too.
                 (dolist (orphan orphan-results)
                   (%check-form-end orphan stream)
                   (push orphan nodes))
                 (when (eq result :eof)
                   (return (values (nreverse nodes) nil)))
                 (%check-form-end result stream)
                 (push result nodes)
                 (%update-package-from-node result)
                 (multiple-value-bind (rt-nodes switched rt-unparsed rt-stop)
                     (%check-in-readtable result stream nodes)
                   (when switched
                     (return (values rt-nodes rt-unparsed rt-stop))))))))
        (reader-error (condition)
          ;; Computed before the NREVERSE, which consumes NODES.
          (let ((covered (%coverage-end nodes)))
            (values (nreverse nodes) covered
                    (%make-stop condition stream covered))))))))

(defun %parse-core (text readtable)
  "Run the Eclector or CL-reader parse loop over TEXT.
*LINE-TABLE* and *PACKAGE* must already be bound by the caller.

Returns (values nodes unparsed-from stop) from whichever loop ran."
  (if readtable
      (let ((custom-rt (%try-switch-readtable readtable)))
        (if custom-rt
            (call-with-lenient-packages
             (lambda ()
               (with-input-from-string (stream text)
                 (%read-remaining-with-cl-reader stream nil custom-rt))))
            (error "Readtable ~S not found." readtable)))
      (%eclector-parse-loop text)))

;;;; -------------------------------------------------------------------------
;;;; Public API
;;;; -------------------------------------------------------------------------

(defun parse-top-level-forms (text &key readtable source-path initial-package)
  "Parse TEXT into a list of CST-NODE values in source order.

Returns (values nodes unparsed-from stop assumed-reads).

Each node is either:
  :EXPR    -- a successfully read Lisp form with byte offsets and line numbers.
  :SKIPPED -- input the reader passed over: a line comment, a block comment, or
              a form a false reader conditional excluded.  A #; datum comment is
              not one of these; see UNPARSED-FROM below.

UNPARSED-FROM is NIL when the parse reached the end of TEXT, and is otherwise
the offset past which NODES describe nothing at all.  The reader stops at the
first input it cannot get past, and the nodes then account for a prefix of the
file rather than for the file.  A caller that treats the list as the whole
contents will draw a conclusion about text nothing ever looked at, which is why
the fact is returned rather than left to be guessed at from the offsets.

A #; datum comment is the common way to reach that state and the one least
likely to be expected, because the file is otherwise perfectly well formed.
The reader signals on it, so the parse ends there, and it also discards the
skipped input already accumulated for the failing read: text between the last
completed form and the datum comment is dropped along with everything below it.

STOP is NIL when UNPARSED-FROM is, and is otherwise a PARSE-STOP giving the line,
the column, and the reader's reason.

ASSUMED-READS lists, in source order, a FOREIGN-SYNTAX object for each undefined
# sub-character read past.  Such a sub-character is read together with the string
directly after it, on the assumption that its macro reads that one string.  With
anything else after it, the parse stops there.  It also stops where the assumption
is in doubt:
  - the string spans lines;
  - more text follows the string directly;
  - a line further down the same form begins with an opening parenthesis, as the
    definitions below would if the form had run on into them;
  - a later string or |...| symbol in the same form has a line below its first
    that begins with (, #, ', or `, after any indentation.
A misread that shows none of these signs is not noticed.  This applies to the
Eclector path only: on the custom-readtable path the readtable decides.

A #. form reads as a READ-TIME-EVAL object holding the unevaluated expression
that follows it, on both the Eclector and the custom-readtable path.  Nothing in
TEXT is evaluated, and a readtable named by READTABLE is copied, not modified.

Keyword arguments:
  READTABLE       -- a named-readtable designator string; when supplied, the
                     standard CL reader is used (Eclector skipped, no comment nodes).
  SOURCE-PATH     -- pathname of the file, used to synthesize a package context
                     for the file's IN-PACKAGE declaration when INITIAL-PACKAGE
                     is not given.
  INITIAL-PACKAGE -- package designator string to bind as *PACKAGE* before parsing.
                     Overrides the IN-PACKAGE extraction from SOURCE-PATH.

Unknown package prefixes are handled leniently: ephemeral stub packages are
created and cleaned up after parsing, with their symbols recorded in
*homeless-due-to-teardown* so display code can suppress spurious #: prefixes."
  (let ((*line-table* (build-line-table text))
        (*source-text* text)
        (*assumed-reads* '())
        (*package* *package*))
    (multiple-value-bind (nodes unparsed-from stop)
        (cond
          (initial-package
           (let ((pkg (or (find-package (string-upcase initial-package))
                          (find-package initial-package))))
             (when pkg
               (setf *package* pkg)))
           (call-with-lenient-packages
            (lambda ()
              (%parse-core text readtable))))
          (source-path
           (call-with-file-package-context
            text
            (lambda ()
              (%parse-core text readtable))))
          (t
           (call-with-lenient-packages
            (lambda ()
              (%parse-core text readtable)))))
      (values nodes unparsed-from stop (reverse *assumed-reads*)))))
