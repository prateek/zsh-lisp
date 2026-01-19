; Comments / strings / literals
(shebang) @comment
(comment) @comment
(string) @string
(number) @number
(keyword) @constant

; Punctuation
"'" @punctuation.special
"#" @punctuation.special

; Keywords / special forms
(list
  (symbol) @keyword.control
  (#match? @keyword.control "^(quote|if|do|ns|load|require|with-exec-stub|with-pipe-stub|with-exec|def!|deftest|use-fixtures|snapshot|defmacro!|let\\*|fn\\*|macroexpand|run-tests|set!|and|or)$"))

; Built-in literals
((symbol) @constant.builtin (#match? @constant.builtin "^(nil|true|false)$"))

; Function position
(list
  (symbol) @function.call)

