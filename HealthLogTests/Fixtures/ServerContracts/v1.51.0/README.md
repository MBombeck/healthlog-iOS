# Server 1.51.0 contract examples

The examples of the server's contract notes for 1.51.0, kept as files. All data
is invented.

- `*.response.json`: an answer as the note prints it, with its envelope.
- `*.request.json`: a body exactly as the app sends it, byte for byte (one
  trailing newline is not part of it). The note's keys, in the sorted order the
  app writes them.

`day-totals/` holds the files the server's own tests wrote for the day totals,
the deletion of `stats:` rows and the meals, unchanged. The app writes the same
bodies in another layout, so they are compared by content.

`newnames/` holds the reads of the note on new names for older apps, as the
server's test wrote them: `aeltere-app` without the feature keys in
`X-HealthLog-Hero-Item-Kinds`, `neue-app` with them.

Read through `Contract151` in `HealthLogTests/Support/Contract151.swift`.
