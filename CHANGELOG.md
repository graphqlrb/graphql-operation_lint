# Changelog

## 0.1.0 (unreleased)

- Initial release.
- Find the schema fields that no document selects with the rule `no-unused-fields`.
- Link each rule in SARIF reports to its description, which GitHub code scanning shows.
- Check the operations in JavaScript, TypeScript, Vue, and Svelte files, such as ``gql`query { id }` ``. They had to be exported to `.graphql` files first.
- Accept acronyms in file names when `match-document-filename` has a `style`, such as `GraphQLInfo.graphql` for `query GraphQLInfo`. Only `GraphQlInfo.graphql` was accepted.
- Say in `unique-operation-name` and `unique-fragment-name` where the first definition is.
- Read no schema from templates, such as the `typeDefs` of Apollo Server, and no regular expression that contains ``gql` ``.
- Do not call a variable unused that an unknown field takes, or that a fragment without a clear definition may take.
- Set `documents.aliases` to the directories of your bundler's aliases, such as `~`, and `#import` comments that use them select the right one of several fragments of a name. In GitLab's frontend, 108 spreads were reported as unclear.
- Do not call a fragment unused, or used in one place, that an unclear spread may take.
- Do not report a syntax error in a JavaScript template in which a `${...}` stands for a part of an operation. An `info` says that it was not checked.
- Do not call a fragment unused in a JavaScript file that reads or writes fragments in the cache of Apollo Client.
- Suggest to exclude a JavaScript file from `documents` when it repeats a definition of a `.graphql` file, because a code generator may have written it.
- Check operations that spread a fragment with several equal definitions, such as those of a `.graphql` file and of the code generated from it. They were reported as unclear.
- Validate an operation as Apollo Client sends it, without the parts marked with `@client` and without `@connection`, `@nonreactive` and `@unmask`. They needed a definition in `schema.sources`.
- Validate the operations in ``graphql`...` `` templates as Relay sends them, with the arguments that `@arguments` passes and without its directives. `naming-convention` accepts their names, which the Relay compiler prescribes. An app with 842 operations got 841 errors and 1,140 warnings that were wrong. `require-selections` does not ask for `id`, and `no-unused-fields` does not report fields such as `id`, `pageInfo` and `Query.node`, because the Relay compiler adds them.
