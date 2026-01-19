// Minimal zsh-lisp grammar for tree-sitter.
// Intended for syntax highlighting and basic navigation.

const SYMBOL = /[^\s()\[\]{}"'`;]+/;

module.exports = grammar({
  name: "zsh_lisp",

  extras: ($) => [/\s/, $.comment],

  word: ($) => $.symbol,

  rules: {
    source_file: ($) => seq(optional($.shebang), repeat($._form)),

    shebang: (_) => token(seq("#!", /.*/)),

    comment: (_) => token(seq(";", /.*/)),

    _form: ($) =>
      choice(
        $.quote,
        $.list,
        $.vector,
        $.map,
        $.set,
        $.string,
        $.number,
        $.keyword,
        $.symbol,
      ),

    quote: ($) => seq("'", $._form),

    list: ($) => seq("(", repeat($._form), ")"),
    vector: ($) => seq("[", repeat($._form), "]"),
    map: ($) => seq("{", repeat($._form), "}"),
    set: ($) => seq("#", "{", repeat($._form), "}"),

    string: (_) =>
      token(
        seq(
          '"',
          repeat(choice(/[^"\\\n]/, /\\./)),
          '"',
        ),
      ),

    number: (_) =>
      token(
        prec(
          2,
          /[-+]?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?/,
        ),
      ),

    keyword: (_) =>
      token(
        prec(
          1,
          seq(":", SYMBOL),
        ),
      ),

    symbol: (_) => token(SYMBOL),
  },
});
