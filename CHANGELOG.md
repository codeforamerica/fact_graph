# Changelog

## Unreleased

### Added

- Resolvers can read dependencies through their module: `data in dependencies: { primary: { dob: } }`. A fact can now depend on facts with the same name in different modules, which previously overwrote each other. Reading such a name directly raises `FactGraph::AmbiguousDependencyError`. Reading a uniquely named dependency directly works as before.
