# Georgian format arguments

Attach Georgian grammatical endings after the complete format argument, for example `%@-ის` or `%@-ს`. The `@` in `%@` is part of Swift's placeholder, not punctuation to remove before a suffix; `%-ის` would break runtime substitution. Keep the placeholder's spelling intact while translating the surrounding sentence.
