# Changelog

## Unreleased

### Breaking

- Resolvers receive `data[:dependencies]` grouped by module: `{ module_name => { fact_name => value } }`, including dependencies from the fact's own module. Facts with the same name in different modules no longer overwrite each other. Update resolvers from `data in dependencies: { tax_year: }` to `data in dependencies: { filing_context: { tax_year: } }`.
