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
