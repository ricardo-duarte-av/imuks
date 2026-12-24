# What the core's tests need on Linux: Swift, and SQLite's headers for GRDB.
FROM swift:6.3.3-noble
RUN apt-get update -qq && apt-get install -yqq libsqlite3-dev && rm -rf /var/lib/apt/lists/*
