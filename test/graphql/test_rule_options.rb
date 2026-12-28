# frozen_string_literal: true

require "minitest/autorun"
require "graphql/operation_lint"

class TestRuleOptions < Minitest::Test
  SCHEMA = GraphQL::Schema.from_definition(<<~GRAPHQL)
    type Query { user(filter: Search, old: Int @deprecated(reason: "Gone")): User node: Node old: Int @deprecated(reason: "Gone") }
    type Mutation { save(a: Int): User }
    interface Node { id: ID! uuid: ID! }
    type User implements Node { id: ID! uuid: ID! name: String friends: [User] old: Int @deprecated(reason: "Gone") }
    type Team implements Node { id: ID! uuid: ID! name: String }
    input Search { tag: Tag old: Tag @deprecated(reason: "Gone") }
    enum Tag { NEW OLD @deprecated(reason: "Gone") }
  GRAPHQL

  # rule => [options, documents (one per line, in files a, b, ...), what is reported: the file, the column, what the rule is about]
  CASES = {
    "naming-convention" => [
      [{}, "query getUser($UserId: Int) { a } mutation SaveUser { a } fragment user_parts on User { a }", ["a:7 getUser", "a:16 UserId", "a:68 user_parts"]],
      [{"operations" => {"style" => "camelCase"}, "mutation" => {"suffix" => "Mutation"}, "fragments" => {"style" => "snake_case"}, "variables" => {"prefix" => "v"}},
        "query getUser($id: Int, $vId: Int) { a } mutation save { a } mutation saveMutation { a } fragment user_parts on User { a }", ["a:16 id", "a:51 save"]],
      [{"fragment_type_prefix" => true}, "fragment UserParts on User { a } fragment Parts on User { a }", ["a:43 Parts"]]
    ],
    "match-document-filename" => [
      [{}, "query a { a }\nquery a { a }\nfragment d on User { a } query c { a }\nfragment X on User { a }\n{ a }", ["b:1 b.graphql a.graphql", "d:1 d.graphql X.graphql"]],
      [{"check_fragments" => false, "style" => "PascalCase"}, "query a { a }\nfragment X on User { a }", ["a:1 a.graphql A.graphql"]],
      [{"suffixes" => {"fragment" => ".part", "mutation" => ".save"}}, "query a { a }\nfragment b on User { a }\nmutation c { a }",
        ["b:1 b.graphql b.part.graphql", "c:1 c.graphql c.save.graphql"]]
    ],
    "max-operations-per-file" => [
      [{}, "query A { a } fragment B on User { a } query C { a }\nquery A { a } fragment B on User { a }", ["a:40 2>1"]],
      [{"max" => 2, "count_fragments" => true}, "query A { a } fragment B on User { a } query C { a }\nquery A { a } query B { a }", ["a:40 3>2"]],
      [{"max" => 0}, "query A { a }", ["a:1 1>0"]]
    ],
    "lone-executable-definition" => [
      [{}, "query A { a } fragment B on User { a }\nquery A { a }", ["a:15"]],
      [{"ignore" => ["fragment"]}, "query A { a } fragment B on User { a }\nquery A { a } fragment B on User { a } mutation C { a }", ["b:40"]]
    ],
    "unique-operation-name" => [
      [{}, "query A { a } { a }\nmutation A { a } { a }", ["b:10"]]
    ],
    "no-unused-fragments" => [
      [{}, "query A { ...B }\nfragment B on User { ...C } fragment C on User { a } fragment D on User { ...E } fragment E on User { a }", ["b:63", "b:91"]],
      [{"ignore" => ["*Parts"]}, "fragment UserParts on User { a } fragment Parted on User { a }", ["a:43"]],
      [{"ignore_paths" => ["b.*"]}, "fragment A on User { a }\nfragment B on User { a }", ["a:10"]]
    ],
    "no-one-place-fragments" => [
      [{}, "query A { ...B ...C }\nquery D { ...C } fragment B on User { a } fragment C on User { a } fragment E on User { a }", ["b:27"]]
    ],
    "selection-set-depth" => [
      [{"max" => 1}, "query A { a { b } }\nquery B { a }\nquery C { ... on Query { a } }", ["a:1 2>1 a > b"]],
      [{"max" => 1, "ignore" => ["edges"]}, "query A { edges { a } }\nquery B { edges { a { b edges { c } } } }", ["b:1 2>1 a > b"]],
      [{"max" => 1}, "query A { __schema { types { name } } }", []],
      [{"max" => 1, "count_introspection" => true}, "query A { __schema { types { name } } }", ["a:1 3>1 __schema > types > name"]]
    ],
    "max-aliases" => [
      [{"max" => 1}, "query A { x: a b }\nquery B { x: a { y: b } }", ["b:1 2>1"]]
    ],
    "max-root-fields" => [
      [{}, "mutation A { a b }\nsubscription B { a b }\nquery C { a b }\nmutation D { a { b c } }", ["a:1 2>1", "b:1 2>1"]],
      [{"max" => {"query" => 1}}, "query A { a ...F }\nquery B { a { b c } }\nfragment F on Query { b }", ["a:1 2>1"]]
    ],
    "max-selections" => [
      [{"max" => 2}, "query A { a { b } }\nquery B { a { b } c }", ["b:1 3>2"]]
    ],
    "no-duplicate-fields" => [
      [{}, "query A { a a: b a(x: 1) a(x: 2) }", []],
      [{}, "query A { a(x: 1, y: [E, $v, null]) a(y: [E, $v, null], x: 1) }", ["a:37"]],
      [{}, 'query A { a(x: E) a(x: "E") b(x: $v) b(x: "v") c(x: null) c(x: {}) d(x: {a: 1}) d(x: {a: 2}) }', []],
      [{}, "query A { x: a y: a a: a a }", ["a:26"]],
      [{}, "query A { a { b b } ... on Query { c c } d { c } }\nfragment F on Query { a a }", ["a:17", "a:38", "b:25"]]
    ],
    "no-deprecated" => [
      [{}, "query A { old user(old: 1, filter: {old: OLD}) { old } }", ["a:11 Query.old", "a:20 Query.user(old:)", "a:37 Search.old", "a:42 Tag.OLD", "a:50 User.old"]],
      [{"include" => %w[arguments enum_values]}, "query A { old user(old: 1, filter: {old: OLD}) { old } }", ["a:20 Query.user(old:)", "a:42 Tag.OLD"]],
      [{"ignore" => ["Query.*", "Tag.OLD"]}, "query A { old user(filter: {tag: OLD}) { old } }", ["a:42 User.old"]]
    ],
    "require-selections" => [
      [{}, "query A { user { name } }\nquery B { user { id } }\nmutation C { save { name } }\nquery D { node { ... on User { id } ... on Team { id } } }",
        ["a:11 User id", "c:14 User id"]],
      [{"fields" => %w[id uuid missing]}, "query A { user { id } }\nquery B { user { name } }", ["a:11 User uuid", "b:11 User id", "b:11 User uuid"]],
      [{"ignore_types" => ["User"]}, "query A { user { name } node { __typename } }", ["a:25 Node id"]],
      [{}, "query A { node { ... on User { id } } }\nfragment F on User { name }", ["a:11 Node id", "b:1 User id"]],
      [{}, "fragment F on User { ...F ...Missing name }", ["a:1 User id"]]
    ],
    "restricted-fields" => [
      [{"fields" => [{"coordinate" => "User"}]}, "query A { node { id ... on User { name } } }\nquery B { user { id } }\nfragment F on User { id }",
        ["a:21 User", "b:11 User", "c:1 User"]],
      [{"fields" => [{"coordinate" => "Search.*"}, {"coordinate" => "Query.user(old:)"}]}, "query A($s: Search) { user(old: 1, filter: {tag: NEW}) { id } }",
        ["a:28 Query.user(old:)", "a:45 Search.tag"]],
      [{"fields" => [{"coordinate" => "User.name", "allow_operations" => ["Admin*"], "allow_paths" => ["c.*"]}]},
        "query AdminList { user { name } }\nquery List { user { name } }\nquery Other { user { name } }\n{ user { name } }", ["b:21 User.name", "d:10 User.name"]],
      [{"fields" => [{"coordinate" => "User.name", "allow_operations" => ["List", "<anonymous>@c*"]}]},
        "query List { user { name } }\nquery List { user { name } }\n{ user { name } }\n{ user { name } }", ["d:10 User.name"]]
    ]
  }.freeze

  CASES.each do |rule, examples|
    define_method("test_#{rule.tr("-", "_")}") do
      examples.each do |options, documents, expected|
        assert_equal expected, lint(rule, options, documents).diagnostics.map { |item| describe(item) }, "#{options} #{documents}"
      end
    end
  end

  def test_default_limits
    {"selection-set-depth" => [10, ->(count) { "query A { #{"a { " * (count - 1)}a#{" }" * count}" }],
      "max-aliases" => [10, ->(count) { "query A { #{"x: a " * count}}" }],
      "max-root-fields" => [10, ->(count) { "query A { #{"a " * count}}" }],
      "max-selections" => [500, ->(count) { "query A { #{"a " * count}}" }]}.each do |rule, (max, document)|
      counts = [max, max + 1].map { |count| lint(rule, {}, document.call(count)).diagnostics.map { |item| item.data.fetch(:count) } }
      assert_equal [[], [max + 1]], counts, rule
    end
  end

  def test_limits_say_where_to_start
    related = lambda do |rule, options, document|
      item = lint(rule, options, document).diagnostics.fetch(0).to_h
      item.fetch(:related).map { |other| [other.fetch(:location).values_at(:path, :column), other.fetch(:message)] }
    end
    document = "query A { x: a ...F } fragment F on User { x: a y: b }"
    assert_equal [[["a.graphql", 44], "2 aliases in this definition"]], related.call("max-aliases", {"max" => 1}, document)
    assert_empty related.call("max-root-fields", {"max" => {"query" => 0}}, document)
  end

  def test_duplicate_fields_of_one_selection_set_have_different_fingerprints
    fingerprints = lint("no-duplicate-fields", {}, "query A { a a b b }").diagnostics.map(&:fingerprint)
    assert_equal [2, 2], [fingerprints.size, fingerprints.uniq.size]
  end

  def test_rejects_options_that_would_check_nothing
    %w[operations query mutation subscription fragments variables].map { |kind| ["naming-convention", {kind => {"style" => "camel"}}] }.push(
      ["max-aliases", {"max" => -1}], ["max-root-fields", {"max" => {"queries" => 1}}], ["max-root-fields", {"max" => {"query" => "1"}}],
      ["max-operations-per-file", {"max" => -1}], ["match-document-filename", {"suffixes" => {"queries" => "x"}}],
      ["match-document-filename", {"suffixes" => {"query" => 1}}], ["no-deprecated", {"include" => ["types"]}],
      ["restricted-fields", {"fields" => ["User.id"]}], ["restricted-fields", {"fields" => [{"coordinate" => ""}]}],
      ["restricted-fields", {"fields" => [{"coordinate" => "User", "paths" => []}]}],
      ["restricted-fields", {"fields" => [{"coordinate" => "User", "allow_paths" => "a"}]}],
      ["restricted-fields", {"fields" => [{"coordinate" => "User", "message" => 1}]}]).each do |rule, options|
      result = lint(rule, options, "query A { user { id } }")
      assert_equal [2, ["core/config-error"]], [result.exit_status, result.diagnostics.map(&:rule_id)], "#{rule} #{options}"
    end
  end

  private

  def lint(rule, options, documents)
    files = documents.lines(chomp: true).each_with_index.to_h { |text, index| ["#{("a".."z").to_a[index]}.graphql", text] }
    GraphQL::OperationLint.lint_documents(documents: files, schema: (SCHEMA if GraphQL::OperationLint.rules[rule].requires_schema?),
      config: {version: 1, extends: [], rules: {rule => {options: options}}})
  end

  def describe(item)
    data = item.data
    subject = if data.key?(:count) then ["#{data[:count]}>#{data[:max]}", *data[:path]&.join(" > ")].join(" ").strip
    elsif data.key?(:type) then data.values_at(:type, :field).join(" ")
    elsif %w[naming-convention match-document-filename].include?(item.rule_id) then item.message.scan(/`([^`]+)`/).flatten.join(" ").delete_suffix(" User")
    else item.coordinate
    end
    ["#{File.basename(item.location.path, ".graphql")}:#{item.location.column}", subject].compact.join(" ")
  end
end
