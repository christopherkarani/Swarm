# School letter

One agent that reads a school letter, adds its dates to a calendar and texts Sam about a clash. `Sources/SchoolLetter`
has no host code, so an iPhone app can import it as it is. `Sources/server` runs it on Linux with Claude and Postgres.

```sh
swift test
docker run -d -p 5432:5432 -e POSTGRES_USER=swarm -e POSTGRES_PASSWORD=swarm postgres:17-alpine
export ANTHROPIC_API_KEY=…
swift run server run school_letter '"Year 4 go to the museum on 31 January 2027."'
```
