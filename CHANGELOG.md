# Changelog

## 0.1.0 (unreleased)

- Initial release.
- Find the schema fields that no document selects with the rule `no-unused-fields`.
- Link each rule in SARIF reports to its description, which GitHub code scanning shows.
- Check the operations in JavaScript, TypeScript, Vue, and Svelte files, such as ``gql`query { id }` ``. They had to be exported to `.graphql` files first.
- Accept acronyms in file names when `match-document-filename` has a `style`, such as `GraphQLInfo.graphql` for `query GraphQLInfo`. Only `GraphQlInfo.graphql` was accepted.
