# GraphQL Operation Linter

Validate GraphQL operations against a schema, resolve shared fragments across files, and apply project conventions such as names, selection depth, and deprecated API usage.

## Installation

This gem is unreleased and requires Ruby 3.3 or later. Place a
`graphql-lint_core` checkout beside this repository or set
`GRAPHQL_LINT_CORE_PATH` to its location. Bundler uses RubyGems when a local Core
checkout is unavailable.

```sh
bundle install
```

## Quick start

```sh
bundle exec ruby exe/graphql-operation-lint check 'operations/**/*.{graphql,gql}' --schema schema.graphql
```

Omit `--schema` to check document syntax, fragment resolution, names, and structure without schema-specific rules.

Run `init --preset strict` to create `.graphql-operation-lint.yml`. Set the source paths before running `check`.

```yaml
version: 1
extends: [recommended]
schema:
  sources: [schema.graphql]
documents:
  include: ['operations/**/*.{graphql,gql}']
  exclude: ['operations/generated/**']
  fragment_resolution: global
rules:
  selection-set-depth:
    options: { max: 8 }
  no-deprecated: error
```

With `fragment_resolution: global`, a file sees the fragments of every document. If several files define a fragment of the same name, a comment such as `#import "./user.fragment.graphql"` selects one. Without such a comment, the spread is an error unless all the definitions are equal. `same_file` ignores fragments of other files.

If the paths of these comments start with an alias of your bundler, such as `~`, set its directory. For a list, the first directory that has the file counts:

```yaml
documents:
  aliases:
    "~": app/assets/javascripts
    ee_else_ce: [ee/app/assets/javascripts, app/assets/javascripts]
```

Globs can also match JavaScript, TypeScript, Vue, and Svelte files, as in `src/**/*.{ts,tsx}`. The linter reads the operations in templates that are marked with `gql`, `graphql`, or `/* GraphQL */`, and reports problems at their line in that file. It ignores interpolations such as `${UserFields}` and finds the fragments by name. A template that cannot be read because a `${...}` stands for a part of an operation, such as a field name, is reported as `core/limited-input` with severity `info`, and not checked. A fragment in a file that calls `readFragment`, `writeFragment`, `updateFragment`, or `watchFragment` of Apollo Client counts as used. Templates that hold only type definitions are left out. Rules about files, such as `match-document-filename`, can `exclude` these paths. `exclude` the files that a code generator writes, such as `src/generated/graphql.tsx`, from `documents`, because they repeat every operation.

Operations are validated as Apollo Client sends them, which is without the parts marked with `@client` and without `@connection`, `@nonreactive`, and `@unmask`. To check the local fields too, or to use other directives that only the client knows, write their definitions to an SDL file and add it to `schema.sources`, as in `[schema.graphql, client.graphql]`:

```graphql
directive @connection(key: String!, filter: [String!]) on FIELD
directive @client(always: Boolean) on FIELD
extend type Query { isLoggedIn: Boolean }
```

This works beside SDL only. Write other sources as SDL first with `--emit-generated-sdl schema.graphql`.

Operations in ``graphql`...` `` templates are validated as Relay sends them. The arguments that `@arguments` passes take the place of the variables in `@argumentDefinitions`, and the other directives of Relay, such as `@refetchable` and `@required`, go away. `naming-convention` accepts the names of these operations and fragments, because the Relay compiler wants them to start with the name of the file. That compiler adds fields such as `id` and `pageInfo` to operations, so `require-selections` does not ask for `id`, and `no-unused-fields` does not report them.

See the [rule reference](docs/rules.md) for configurable checks and options, and the [shared configuration](https://github.com/graphqlrb/graphql-lint_core/blob/main/docs/configuration.md) for schema sources, `ignore` entries, and output formats. Use `rules` to see preset membership. Choose `strict` for filename, document layout, and selection limits. Choose `all` to enable every rule with its default options, except `no-unused-fields`.

If the repository has the schema and the operations of all its clients, turn on `no-unused-fields: warning` to find the fields that you can remove.

```sh
bundle exec ruby exe/graphql-operation-lint check --format github --format sarif:operations.sarif
```

The CLI exits with 0 for success, 1 for findings that reach the failure threshold, 2 for invalid configuration or unusable input, and 3 for an internal error. The default threshold is `error`.

To adopt the linter with existing findings, commit the baseline from `baseline update`. Run `baseline prune` after fixing recorded findings.

## Ruby API

```ruby
require "graphql/operation_lint"

result = GraphQL::OperationLint.lint_documents(
  schema: "sdl:schema.graphql",
  documents: {
    "GetUser.graphql" => "query GetUser { user { id name } }"
  }
)

result.reportable.each { |diagnostic| puts diagnostic.message }
exit result.exit_status
```

Use `GraphQL::OperationLint.run(config: ".graphql-operation-lint.yml")` to load files through configuration. The config `require` option and the `ruby:` schema source execute Ruby code. Use trusted files and review their changes before running them in CI.

## Development

Run `bundle exec rake test docs:check build` at this repository's root. Run
`bundle exec rake docs:generate` after changing rule metadata. This gem has its
own version and accepts Core 0.1.x. Before Core is published, GitHub CI can
use a public Core checkout named by the `GRAPHQL_LINT_CORE_REPOSITORY`
repository variable (`owner/repository`). The release workflow resolves Core
from RubyGems.

Minitest and RSpec groups can include `GraphQL::OperationLint::TestHelper` after
requiring `graphql/operation_lint/test_helper`. Its `lint_fixture(directory)`
method reads fixture documents and uses `schema.graphql` when present.

## License

[MIT](LICENSE.txt)
