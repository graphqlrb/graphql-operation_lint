# frozen_string_literal: true

require "minitest/autorun"
require "tempfile"
require "tmpdir"
require "graphql/operation_lint"

class OperationLintTest < Minitest::Test
  SCHEMA = <<~GRAPHQL
    type Query {
      user(filter: Search, oldArgument: Int @deprecated(reason: "Use filter")): User
      other: String
    }
    type User {
      id: ID!
      name: String
      legacy: String @deprecated(reason: "Use name")
      friends: [User!]!
    }
    input Search {
      oldFilter: Tag @deprecated(reason: "Use tag")
      tag: Tag
    }
    enum Tag {
      OLD @deprecated(reason: "Use NEW")
      NEW
    }
  GRAPHQL

  def test_operation_api_works_without_loading_other_products
    assert defined?(GraphQL::OperationLint), "The gem should expose GraphQL::OperationLint"
    assert_respond_to GraphQL::OperationLint, :lint_documents
  end

  def test_finds_schema_fields_that_no_document_selects
    types = <<~GRAPHQL
      type Query { node: Node actor: Actor user: User old: Int }
      interface Node { id: ID age: Int }
      type User implements Node { id: ID age: Int email: String }
      type Bot implements Node { id: ID age: Int owner: User }
      union Actor = User | Bot
      input By { a: Int }
    GRAPHQL
    documents = { "a.graphql" => "query A { node { id } actor { ... on Bot { age } } user { __typename } nope }",
                  "b.graphql" => "fragment Unused on Bot { owner { __typename } }" }
    lint_fields = lambda do |settings|
      Tempfile.create(["schema", ".graphql"]) do |file|
        File.write(file.path, types)
        result = lint(documents, schema: file.path, config: { version: 1, extends: [], rules: { "no-unused-fields" => settings } })
        result.diagnostics.sort_by(&:coordinate)
      end
    end
    findings = lint_fields.call("warning")
    assert_equal ["Node.age", "Query.old", "User.age", "User.email"], findings.map(&:coordinate)
    assert_equal "No document selects the field `User.email`.", findings.last.message
    assert_equal [3, 45], [findings.last.location.line, findings.last.location.column]
    assert_equal ["Node.age"], lint_fields.call({ "exclude" => ["User.*", "Query.*"] }).map(&:coordinate)
  end

  def test_recommended_rules_run_without_schema
    result = lint({ "a.gql" => "{ user { name name } ...Unknown }" })
    assert_equal 1, result.exit_status
    %w[no-anonymous-operations no-duplicate-fields operation/schema-less spec/known-fragment-names].each do |id|
      assert_includes ids(result), id
    end
    refute_includes ids(result), "spec/fields-on-correct-type"
    assert_match(/Skipped \d+ rules because no schema was supplied\./, diagnostic(result, "operation/schema-less").message)
  end

  def test_spec_rules_can_be_disabled
    documents = { "query.gql" => "query GetUser { user { missing } }" }
    assert_includes ids(lint(documents, schema: schema)), "spec/fields-on-correct-type"
    assert_empty ids(lint(documents, schema: schema, rules: { "spec/fields-on-correct-type" => "off" }))
  end

  def test_spec_rule_uses_configured_severity_and_reports_how_to_fix_unresolved_fragment
    result = lint({ "a.gql" => "query Q { ...Missing }" }, rules: { "spec/known-fragment-names" => "warning" })
    finding = diagnostic(result, "spec/known-fragment-names")

    assert_equal :warning, finding.severity
    assert_equal "Fragment `Missing` could not be resolved.", finding.message
    assert_equal "Update the document to satisfy the GraphQL validation rule.", finding.suggestion
  end

  def test_a_duplicate_that_a_code_generator_may_have_written_says_so
    text = "query GetUser { user { ...Shared } }\nfragment Shared on User { name }"
    hints = ->(documents) { lint(documents).diagnostics.select { |item| item.rule_id.start_with?("unique-") }.map(&:suggestion).uniq }
    assert_equal ["If a code generator wrote `a%b.api.ts`, exclude it from `documents`."], hints.({ "a.graphql" => text, "a%b.api.ts" => "gql`\n  #{text.sub(" {", "{ ")}`" })
    others = ["Use a name that is unique in the selected scope.", "Use a unique name and update the corresponding fragment spreads."]
    assert_equal others, hints.({ "a.graphql" => text, "b.ts" => "gql`#{text.sub("on User {", "on User { id").sub("{ ...", "{ id ...")}`" })
    assert_equal others, hints.({ "a.graphql" => text, "b.graphql" => text })
    assert_equal others, hints.({ "a.ts" => "gql`#{text}`", "b.ts" => "gql`#{text}`" })
  end

  def test_duplicates_report_related_definition_and_can_use_directory_scope
    documents = {
      "a/user.gql" => "query GetUser { user { name } } fragment Shared on User { name }",
      "b/user.gql" => "query GetUser { user { id } } fragment Shared on User { id }"
    }
    result = lint(documents)
    duplicates = result.diagnostics.select { |diagnostic| diagnostic.rule_id.start_with?("unique-") }
    assert_equal %w[unique-operation-name unique-fragment-name], duplicates.map(&:rule_id)
    assert_equal ["Operation `GetUser` is already defined in `a/user.gql:1`.", "Fragment `Shared` is already defined in `a/user.gql:1`."], duplicates.map(&:message)
    duplicates.each do |diagnostic|
      assert_equal "b/user.gql", diagnostic.location.path
      assert_equal "a/user.gql", diagnostic.related.first.fetch(:location).path
    end
    scoped = lint(documents, rules: { "unique-operation-name" => { options: { scope: "directory" } } })
    refute_includes ids(scoped), "unique-operation-name"
  end

  def test_fragments_that_an_unclear_spread_may_take_are_not_unused_or_in_one_place
    documents = {
      "a/bits.gql" => "fragment Bits on User { ...Leaf }",
      "b/bits.gql" => "fragment Bits on User { id }",
      "leaf.gql" => "fragment Leaf on User { name }",
      "dead.gql" => "fragment Dead on User { id }",
      "q.gql" => "query GetUser { user { ...Bits } }"
    }
    result = lint(documents, rules: { "no-unused-fragments" => "warning", "no-one-place-fragments" => "warning" })
    assert_equal ["Fragment `Dead` is unused."], result.diagnostics.grep(->(item) { item.rule_id.start_with?("no-") }).map(&:message)
  end

  def test_unused_and_one_place_fragments_follow_actual_spread_nodes
    documents = {
      "a.gql" => "query GetUser { user { ...Used ...Used } }",
      "fragments.gql" => "fragment Used on User { ...Leaf } fragment Leaf on User { name } fragment Unused on User { ...Dead }",
      "lib/dead.gql" => "fragment Dead on User { id }"
    }
    result = lint(documents, rules: {
      "no-unused-fragments" => { options: { ignore_paths: ["lib/**"] } },
      "no-one-place-fragments" => "warning"
    })
    assert_match(/Unused/, diagnostic(result, "no-unused-fragments").message)
    assert_equal 1, ids(result).count("no-unused-fragments")
    assert_match(/Leaf/, diagnostic(result, "no-one-place-fragments").message)
  end

  def test_deprecation_reasons_end_with_one_period
    schema = GraphQL::Schema.from_definition(<<~GRAPHQL)
      type Query { a: Int @deprecated(reason: "Use b.") b: Int @deprecated(reason: "Use c") }
    GRAPHQL
    result = lint({ "query.gql" => "query GetNumbers { a b }" }, schema: schema)
    messages = result.diagnostics.select { |diagnostic| diagnostic.rule_id == "no-deprecated" }.map(&:message)
    assert_equal ["Use b.", "Use c."], messages.map { |message| message.split("reason: ").last }
  end

  def test_deprecated_literal_members_are_reported_once_with_all_operations
    documents = {
      "query.gql" => "query GetUser { ...Shared } query ListUsers { ...Shared }",
      "fragment.gql" => "fragment Shared on Query { user(oldArgument: 1, filter: { oldFilter: OLD }) { legacy } }"
    }
    result = lint(documents, schema: schema)
    findings = result.diagnostics.select { |diagnostic| diagnostic.rule_id == "no-deprecated" }
    assert_equal %w[Query.user(oldArgument:) Search.oldFilter Tag.OLD User.legacy], findings.map(&:coordinate)
    assert findings.all? { |diagnostic| diagnostic.operations == %w[GetUser ListUsers] }
    assert_match(/uses deprecated field `User.legacy`\. Deprecation reason: Use name\./, findings.last.message)
    assert_equal "Migrate to the alternative described in the deprecation reason.", findings.last.suggestion
  end

  def test_naming_and_filename_options
    documents = { "queries\\wrong.gql" => "query get_user($Bad: Int) { user { name } } fragment Details on User { id }" }
    result = lint(documents, rules: {
      "naming-convention" => { options: { query: { suffix: "Query" }, fragment_type_prefix: true } },
      "match-document-filename" => { options: { style: "kebab-case", suffixes: { query: ".query" } } }
    })
    assert_equal 3, ids(result).count("naming-convention")
    assert_match(/get-user.query.gql/, diagnostic(result, "match-document-filename").message)
  end

  def test_relay_adds_fields_to_operations
    types = GraphQL::Schema.from_definition(<<~GRAPHQL)
      type Query { node(id: ID): User users: Users nodes: Int }
      type Users { edges: [Edge] pageInfo: PageInfo total: Int }
      type Edge { cursor: String node: User }
      type PageInfo { endCursor: String }
      type User { id: ID key: ID name: String }
    GRAPHQL
    rules = { "no-unused-fields" => "warning", "require-selections" => { options: { fields: %w[id key] } } }
    found = lambda do |tag|
      result = lint({ "a.js" => "#{tag}`query A { users { edges { node { name } } } }`" }, schema: types, rules: rules)
      result.diagnostics.map { |item| item.data[:field] || item.coordinate }.sort
    end
    assert_equal %w[Edge.cursor PageInfo.endCursor Query.node Query.nodes User.id User.key Users.pageInfo Users.total id key], found.("gql")
    assert_equal %w[Query.nodes User.key Users.total key], found.("graphql")
  end

  def test_relay_prescribes_the_names_of_operations_and_fragments
    text = "`query usersRoutes_ListQuery($Bad: Int) { user { ...user_User } } fragment user_User on User { id }`"
    rules = { "naming-convention" => { options: { fragment_type_prefix: true } } }
    names = lambda do |tag|
      found = lint({ "a.js" => tag + text }, rules: rules).diagnostics.select { |item| item.rule_id == "naming-convention" }
      found.map { |item| item.message[/`(.+?)`/, 1] }.sort
    end
    assert_equal %w[Bad user_User user_User usersRoutes_ListQuery], names.("gql")
    assert_equal %w[Bad], names.("graphql")
  end

  def test_a_filename_can_keep_the_acronyms_of_the_name
    documents = { "GetCRMUser.gql" => "query GetCRMUser { user { name } }", "GetCrmTeam.gql" => "query GetCRMTeam { user { name } }" }
    mismatches = lambda do |style|
      lint(documents, rules: { "match-document-filename" => { options: { style: style } } })
        .diagnostics.select { |item| item.rule_id == "match-document-filename" }.map { |item| item.location.path }
    end
    assert_empty mismatches.call("PascalCase")
    assert_equal ["GetCrmTeam.gql"], mismatches.call("as_is")
  end

  def test_file_rules_can_count_and_ignore_fragments
    documents = { "user.gql" => "query GetUser { user { ...Parts } } fragment Parts on User { name }" }
    result = lint(documents, rules: {
      "max-operations-per-file" => { options: { count_fragments: true } },
      "lone-executable-definition" => { options: { ignore: ["fragment"] } }
    })
    assert_includes ids(result), "max-operations-per-file"
    refute_includes ids(result), "lone-executable-definition"
  end

  def test_structural_limits_expand_fragments_and_count_aliases
    documents = {
      "query.gql" => "query GetUser { ...Both other }",
      "details.gql" => "fragment Both on Query { a: user { ... on User { friends { name } } } b: user { ...Names ...Names } } fragment Names on User { aliasName: name }"
    }
    result = lint(documents, rules: {
      "selection-set-depth" => { options: { max: 2 } },
      "max-aliases" => { options: { max: 3 } },
      "max-root-fields" => { options: { max: { query: 2 } } },
      "max-selections" => { options: { max: 6 } }
    })
    assert_equal 3, diagnostic(result, "selection-set-depth").data.fetch(:count)
    assert_equal "details.gql", diagnostic(result, "selection-set-depth").related.first.fetch(:location).path
    assert_equal 4, diagnostic(result, "max-aliases").data.fetch(:count)
    assert_equal 3, diagnostic(result, "max-root-fields").data.fetch(:count)
    assert_equal 7, diagnostic(result, "max-selections").data.fetch(:count)
  end

  def test_require_selections_reuses_fragments_on_the_same_type
    documents = {
      "query.gql" => "query GetUser { user { ...Identity friends { name } } }",
      "id.gql" => "fragment Identity on User { ... on User { id } }"
    }
    result = lint(documents, schema: schema, rules: { "require-selections" => "warning" })
    findings = result.diagnostics.select { |diagnostic| diagnostic.rule_id == "require-selections" }
    assert_equal 1, findings.length
    assert_equal "User.friends", findings.first.coordinate
  end

  def test_require_selections_counts_fields_selected_around_an_inline_fragment
    types = GraphQL::Schema.from_definition(<<~GRAPHQL)
      type Query { user: User search: [Result!]! }
      union Result = User | Team
      type User { id: ID! name: String }
      type Team { id: ID! name: String }
    GRAPHQL
    documents = {
      "around.gql" => "query Around { user { id ... on User { name } ... @include(if: true) { name } } }",
      "beside.gql" => "query Beside { search { ... on User { id } ... on User { name } } }",
      "fragment.gql" => "fragment Bits on User { ...Id ... on User { name } } fragment Id on User { id }",
      "missing.gql" => "query Missing { search { ... on User { id } ... on Team { name } } }"
    }
    result = lint(documents, schema: types, rules: { "require-selections" => "warning" })
    findings = result.diagnostics.select { |diagnostic| diagnostic.rule_id == "require-selections" }
    assert_equal [["missing.gql", "The selection set on `Team` does not select `id`."]],
      findings.map { |diagnostic| [diagnostic.location.path, diagnostic.message] }
  end

  def test_require_selections_reports_a_selection_set_once_and_no_root_types
    types = GraphQL::Schema.from_definition(<<~GRAPHQL)
      interface Node { id: ID! }
      type Query implements Node { id: ID! node: Node }
      type User implements Node { id: ID! name: String query: Query }
      type Team implements Node { id: ID! name: String }
    GRAPHQL
    documents = {
      "once.gql" => "query Once { node { ... on User { name query { node { id } } } ... on Team { name } } }",
      "root.gql" => "fragment Root on Query { node { id } ... on Query { node { id } } }"
    }
    result = lint(documents, schema: types, rules: { "require-selections" => "warning" })
    findings = result.diagnostics.select { |diagnostic| diagnostic.rule_id == "require-selections" }
    assert_equal [["once.gql", "Query.node"]], findings.map { |diagnostic| [diagnostic.location.path, diagnostic.coordinate] }
  end

  def test_require_selections_checks_an_interface_that_no_type_implements
    documents = { "q.gql" => "query Q { node { __typename } }", "r.gql" => "query R { node { id } }" }
    with_file("schema.graphql", "type Query { node: Node } interface Node { id: ID! }") do |schema|
      result = lint(documents, schema: schema, config: { version: 1, extends: [], rules: { "require-selections" => "warning" } })
      assert_equal [["require-selections", "q.gql"]], result.diagnostics.map { |item| [item.rule_id, item.location&.path] }
    end
  end

  def test_duplicate_arguments_are_compared_without_source_order
    docs = { "q.gql" => <<~GRAPHQL }
      query Q {
        user(filter: { tag: NEW, oldFilter: NEW }, oldArgument: 1) { name }
        user(oldArgument: 1, filter: { oldFilter: NEW, tag: NEW }) { id }
        otherUser: user { name }
      }
    GRAPHQL
    assert_equal 1, ids(lint(docs)).count("no-duplicate-fields")
  end

  def test_fields_with_different_directives_are_not_duplicates
    lines = lambda do |*fields|
      lint({ "q.gql" => "query Q($a: Boolean!, $b: Boolean!) {\n#{fields.join("\n")}\n}" }).diagnostics
        .select { |item| item.rule_id == "no-duplicate-fields" }.map { |item| item.location.line }
    end
    assert_empty lines.("user @include(if: $a) { id name }", "user @skip(if: $a) { id }", "user @include(if: $b) { name }")
    assert_equal [3], lines.("other @include(if: $a)", "other @include(if: $a)", "other @include(if: true)")
  end

  def test_restricted_fields_respect_operation_and_path_allowlists
    documents = {
      "q.gql" => "query InternalRead { ...Shared } query ClientRead { ...Shared }",
      "fragment.gql" => "fragment Shared on Query { user(oldArgument: 1) { legacy } }"
    }
    rule = { options: { fields: [
      { coordinate: "User.legacy", allow_operations: ["Internal*"], message: "Use User.name." },
      { coordinate: "Query.user(oldArgument:)", allow_paths: ["fragment.gql"] }
    ] } }
    result = lint(documents, schema: schema, rules: { "restricted-fields" => rule })
    matches = result.diagnostics.select { |diagnostic| diagnostic.rule_id == "restricted-fields" }
    assert_equal ["User.legacy"], matches.map(&:coordinate)
    assert_equal ["ClientRead"], matches.first.operations
    assert_equal "Use User.name.", matches.first.message
  end

  def test_custom_definition_rule_receives_typed_fields_and_can_report_once
    rule = Class.new(GraphQL::OperationLint::Rule) do
      id "app/limit-friends"
      category :custom
      default_severity :error
      requires_schema
      walk :definitions
      message :violation, "Avoid `%{coordinate}`."

      def on_field(field)
        report(field, :violation, location: :name) if field.coordinate == "User.friends"
      end
    end
    GraphQL::OperationLint.register_rule(rule)

    documents = {
      "q.gql" => "query Q { ...Shared } query R { ...Shared }",
      "shared.gql" => "fragment Shared on Query { user { friends { id } } }"
    }
    options = { "app/limit-friends" => "error" }
    result = lint(documents, schema: schema, rules: options)
    finding = result.diagnostics.select { |diagnostic| diagnostic.rule_id == "app/limit-friends" }
    assert_equal 1, finding.size
    assert_equal %w[Q R], finding.first.operations
    assert_equal "shared.gql", finding.first.location.path
    assert_equal "Avoid `User.friends`.", finding.first.message
    refute_includes ids(lint(documents, rules: options)), "app/limit-friends"
  end

  def test_a_rule_that_walks_operations_sees_a_fragment_once_for_each_operation
    rule = Class.new(GraphQL::OperationLint::Rule) do
      id "app/fields-of-operations"
      requires_schema
      walk :operations
      def on_field(field) = report(field, :selected)
    end
    assert_same rule, GraphQL::OperationLint.register_rule(rule)

    documents = { "q.gql" => "query Q { ...Shared } query R { ...Shared } fragment Shared on Query { other }" }
    operations = lambda do |**input|
      result = lint(documents, config: { version: 1, extends: [], rules: { "app/fields-of-operations" => "error" } }, **input)
      result.diagnostics.select { |item| item.rule_id == "app/fields-of-operations" }.map(&:operations)
    end
    assert_equal [["Q"], ["R"]], operations.call(schema: schema)
    assert_empty operations.call
  end

  def test_only_new_rules_with_a_namespace_can_be_registered
    core_rule = Class.new(GraphQL::LintCore::Rule) { id "app/other-base" }
    without_id = Class.new(GraphQL::OperationLint::Rule)
    without_namespace = Class.new(GraphQL::OperationLint::Rule) { id "no-namespace" }
    [:"app/symbol", core_rule, without_id, without_namespace].each do |rule|
      error = assert_raises(GraphQL::LintCore::ConfigError, rule.inspect) { GraphQL::OperationLint.register_rule(rule) }
      assert_match(/require a namespace and must inherit/, error.message)
    end

    first, second = Array.new(2) { Class.new(GraphQL::OperationLint::Rule) { id "app/registered-twice" } }
    GraphQL::OperationLint.register_rule(first)
    error = assert_raises(GraphQL::LintCore::ConfigError) { GraphQL::OperationLint.register_rule(second) }
    assert_equal "Rule `app/registered-twice` is already registered.", error.message
    assert_same first, GraphQL::OperationLint.rules.fetch("app/registered-twice")
  end

  def test_exclude_only_and_except_narrow_what_is_reported
    documents = { "a/q.gql" => "query one { user { legacy missing } }", "b/q.gql" => "query two { user { legacy } }" }
    found = lambda do |settings = {}, **config|
      rules = { "naming-convention" => "warning", "no-deprecated" => "warning", "spec/fields-on-correct-type" => "error" }.merge(settings)
      lint(documents, schema: schema, config: { version: 1, extends: [], rules: rules, **config })
        .diagnostics.map { |item| "#{File.dirname(item.location.path)} #{item.rule_id}" }.sort
    end
    all = ["a naming-convention", "a no-deprecated", "a spec/fields-on-correct-type", "b naming-convention", "b no-deprecated"]

    assert_equal all, found.call
    assert_equal all.values_at(1, 2, 3, 4), found.call({ "naming-convention" => { "exclude" => ["a/**"] } })
    assert_equal all.values_at(0, 2, 3), found.call({ "no-deprecated" => { "exclude" => ["User.*"] } })
    assert_equal all.values_at(0, 1, 3, 4), found.call({ "spec/fields-on-correct-type" => { "exclude" => ["a/*.gql"] } })
    assert_equal all.values_at(1, 4), found.call(only: ["no-deprecated"])
    assert_equal all.values_at(0, 2, 3), found.call(except: ["no-deprecated"])
  end

  def test_an_unknown_rule_is_a_configuration_error_with_a_suggestion
    result = lint({ "q.gql" => "query Q { other }" }, rules: { "no-deprecate" => "error" })
    assert_equal 2, result.exit_status
    assert_equal "Unknown operation rule `no-deprecate`. Did you mean no-deprecated?", result.diagnostics.fetch(0).message
    %i[only except].each do |setting|
      result = lint({ "q.gql" => "query Q { other }" }, config: { version: 1, setting => ["no-deprecate"] })
      assert_equal ["Unknown operation rule `no-deprecate`. Did you mean no-deprecated?"], result.diagnostics.map(&:message), setting
    end
  end

  def test_a_rule_that_raises_is_reported_once_and_the_others_still_run
    rule = Class.new(GraphQL::OperationLint::Rule) do
      id "app/broken"
      def on_field(field) = raise("cannot check #{field.node.name}")
    end
    GraphQL::OperationLint.register_rule(rule)
    result = nil
    check = ->(config) { lint({ "q.gql" => "query q { a b }" }, rules: { "app/broken" => "warning" }, config: config) }
    assert_silent { result = check.call({ version: 1 }) }

    assert_equal 1, result.exit_status
    assert_equal [["Rule `app/broken` failed: cannot check a", 11]],
      result.diagnostics.select { |item| item.rule_id == "core/rule-error" }.map { |item| [item.message, item.location.column] }
    assert_includes ids(result), "naming-convention"
    assert_output("", /cannot check a/) { check.call({ version: 1, debug: true }) }
  end

  def test_a_rule_can_be_turned_off_or_on_without_a_severity
    rules = { "no-duplicate-fields" => false, "no-anonymous-operations" => true }
    result = lint({ "q.gql" => "{ a a }" }, config: { version: 1, extends: [], rules: rules })
    assert_equal [["no-anonymous-operations", :error]],
      result.diagnostics.map { |item| [item.rule_id, item.severity] }
  end

  def test_reports_how_many_rules_need_a_schema
    rules = %w[no-deprecated require-selections restricted-fields spec/scalar-leafs spec/known-fragment-names naming-convention]
    result = lint({ "q.gql" => "query Q { a }" }, config: { version: 1, extends: [], rules: rules.to_h { |rule| [rule, "error"] } })
    assert_equal ["Skipped 4 rules because no schema was supplied."], result.diagnostics.map(&:message)
  end

  def test_result_counts_the_documents
    result = lint({ "a.gql" => "query A { a } query B { ...C }", "c.gql" => "fragment C on Query { a }", "d.gql" => "fragment D on Query { a }" })
    assert_equal({ documents: 3, operations: 2, fragments: 2 }, result.stats.slice(:documents, :operations, :fragments))
  end

  def test_unusable_input_ends_the_run
    documents = { "q.gql" => "{ missing }" }
    result = nil
    assert_silent { result = lint({}) }
    assert_equal [[2, "core/config-error", true, "No GraphQL documents match the specified input."]], outcome(result)
    assert_output("", /No GraphQL documents match/) { lint({}, config: { version: 1, debug: true }) }

    with_file("schema.graphql", "type Query {") do |schema|
      assert_equal [[2, "core/syntax-error", true]], outcome(lint(documents, schema: schema)).map { |item| item.first(3) }
    end

    source = Object.new
    def source.each_document = raise("cannot list documents")
    assert_equal [[3, "core/internal-error", false, "cannot list documents"]], outcome(lint(source))
  end

  def test_suppression_comments_work_in_documents_and_schemas
    documents = { "q.gql" => "# graphql-lint-disable-file no-anonymous-operations\n{ other }" }
    config = { version: 1, suppression: { report_unused: "warning" } }
    with_file("schema.graphql", "# graphql-lint-disable-file\ntype Query { other: Int }") do |schema|
      result = lint(documents, schema: schema, config: config)
      assert_equal [["schema.graphql", "core/unused-suppression"]],
        result.reportable.map { |item| [File.basename(item.location.path), item.rule_id] }
    end
  end

  def test_extensions_of_the_configuration_can_register_rules
    with_file("extension.rb", <<~RUBY) do |extension|
      GraphQL::OperationLint.register_rule(Class.new(GraphQL::OperationLint::Rule) do
        id "app/extension"
        def on_operation(operation) = report(operation, :seen)
      end)
    RUBY
      result = lint({ "q.gql" => "query Q { a }" }, config: { version: 1, require: [extension], rules: { "app/extension" => "error" } })
      assert_includes ids(result), "app/extension"
    end
  end

  def test_validation_stops_at_the_configured_limits
    limits = []
    probe = TracePoint.new(:call) { |call| limits << %i[timeout max_errors].map { |name| call.binding.local_variable_get(name) } }
    documents = { "q.gql" => "query Q { #{Array.new(110) { |number| "f#{number} " }.join}}" }
    counts = [{}, { validation: { timeout: 90.5, max_errors: 7 } }].map do |settings|
      probe.enable(target: GraphQL::StaticValidation::Validator.instance_method(:validate)) do
        ids(lint(documents, schema: schema, config: { version: 1, **settings })).count("spec/fields-on-correct-type")
      end
    end
    assert_equal [[5, 100], [90.5, 7]], limits
    assert_equal [100, 7], counts
  end

  def test_test_helper_lints_a_directory_of_fixtures
    require "graphql/operation_lint/test_helper"
    helper = Object.new.extend(GraphQL::OperationLint::TestHelper)
    Dir.mktmpdir do |home|
      Dir.mkdir(File.join(home, "sub"))
      File.write(File.join(home, "a.graphql"), "query A { b { missing } }")
      File.write(File.join(home, "sub/b.gql"), "query B { b }")
      File.write(File.join(home, "notes.txt"), "not a document")
      found = lambda do |directory|
        result = helper.lint_fixture(directory, rules: { "spec/fields-on-correct-type" => "error" }, config: { version: 1, extends: [] })
        [result.stats.fetch(:documents), result.diagnostics.map { |item| [item.rule_id, item.location&.path] }]
      end
      assert_equal [2, [["operation/schema-less", nil]]], found.call(home)

      File.write(File.join(home, "schema.graphql"), "type Query { b: Query }")
      assert_equal [2, [["spec/fields-on-correct-type", "a.graphql"]]], found.call(home)

      previous = ENV["HOME"]
      begin
        ENV["HOME"] = home
        assert_equal [2, [["spec/fields-on-correct-type", "a.graphql"]]], found.call("~")
      ensure
        ENV["HOME"] = previous
      end
    end
  end

  def test_rake_task_fails_when_an_operation_has_errors
    require "graphql/operation_lint/rake_task"
    Dir.mktmpdir do |directory|
      document = File.join(directory, "q.graphql")
      GraphQL::OperationLint::RakeTask.new(:operation_lint_test) do |task|
        task.config = { version: 1, extends: [], documents: { include: [document] } }
        task.overrides = { "rules" => { "no-anonymous-operations" => "error" } }
      end
      task = Rake::Task[:operation_lint_test]

      File.write(document, "query Q { a }")
      capture_io { task.execute }
      File.write(document, "{ a }")
      output, = capture_io { assert_equal 1, assert_raises(SystemExit) { task.execute }.status }
      assert_includes output, "no-anonymous-operations"
    end
  end

  def test_rake_task_is_described_and_needs_no_options
    require "graphql/operation_lint/rake_task"
    recorded = Rake::TaskManager.record_task_metadata
    Rake::TaskManager.record_task_metadata = true
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "q.graphql"), "query Q { a }")
      File.write(File.join(directory, ".graphql-operation-lint.yml"), "version: 1\ndocuments: { include: [q.graphql] }\n")
      GraphQL::OperationLint::RakeTask.new
      task = Rake::Task[:operation_lint]
      assert_equal "Lint GraphQL operations", task.comment
      assert_output(/no schema was supplied/) { Dir.chdir(directory) { task.execute } }
    end
  ensure
    Rake::TaskManager.record_task_metadata = recorded
  end

  def test_invalid_settings_are_configuration_errors
    timeout = "validation.timeout must be a positive number."
    max_errors = "validation.max_errors must be a positive integer."
    [
      [{ documents: { include: "a" } }, "documents.include must be a list of strings."],
      [{ documents: { exclude: [1] } }, "documents.exclude must be a list of strings."],
      [{ documents: { fragment_resolution: "local" } }, "documents.fragment_resolution must be one of global, same_file."],
      *["app", { "~" => 1 }, { "~" => [nil] }].map do |value|
        [{ documents: { aliases: value } }, "documents.aliases must map each name to a directory or a list of directories."]
      end,
      [{ schema: { source: [] } }, "Unknown setting schema.source. Did you mean \"sources\"?"],
      [{ schema: { prelude: "a" } }, "schema.prelude must be a list of strings."],
      [{ schema: { skip_checks: "a" } }, "schema.skip_checks must be a list of strings."],
      [{ validation: { time_out: 1 } }, "Unknown setting validation.time_out. Did you mean \"timeout\"?"],
      *["5", 0, -1, Float::INFINITY].map { |value| [{ validation: { timeout: value } }, timeout] },
      *["5", 0, 1.5].map { |value| [{ validation: { max_errors: value } }, max_errors] }
    ].each do |config, message|
      assert_equal [[2, "core/config-error", true, message]], outcome(lint({ "q.gql" => "query Q { other }" }, config: { version: 1, **config })), config
    end
  end

  def test_invalid_options_and_yaml_keys_are_configuration_errors
    assert_equal 2, lint({ "q.gql" => "query Q { other }" }, rules: {
      "selection-set-depth" => { options: { max: -1 } }
    }).exit_status
    assert_equal 2, lint({ "q.gql" => "query Q { other }" }, config: {
      documents: { fragment_resoluton: "same_file" }
    }).exit_status
  end

  private

  def lint(documents, schema: nil, rules: {}, config: nil)
    assert GraphQL::OperationLint.respond_to?(:lint_documents)
    GraphQL::OperationLint.lint_documents(documents: documents, schema: schema, rules: rules, config: config)
  end

  def schema
    @schema ||= GraphQL::Schema.from_definition(SCHEMA)
  end

  def with_file(name, text)
    Dir.mktmpdir do |directory|
      path = File.join(directory, name)
      File.write(path, text)
      yield path
    end
  end

  def outcome(result)
    result.diagnostics.map { |item| [result.exit_status, item.rule_id, item.fatal?, item.message] }
  end

  def ids(result)
    result.diagnostics.map(&:rule_id)
  end

  def diagnostic(result, id)
    result.diagnostics.find { |item| item.rule_id == id } ||
      flunk("Expected #{id}, got #{result.diagnostics.map { |item| [item.rule_id, item.message] }.inspect}")
  end
end
