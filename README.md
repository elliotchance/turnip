# turnip

turnip organizes audio files, and it specializes in DJ mixes (radio shows,
podcasts and live sets), which are often downloaded or ripped and so tend to
have missing, inconsistent or junk metadata.

turnip is written in [V](https://vlang.io). It's a CLI and a web app.

## Goals

1. **Organize audio files, with DJ mixes first.** A mix isn't an album track: it
   belongs to a show and an episode, it's long, and it has a tracklist inside
   it. turnip should understand that, rather than treating a mix as a single
   very long song.

2. **The file tags are the source of truth.** turnip has its own database, but
   as much data as possible is kept in the tags of the files themselves. The
   database is an index that can be rebuilt from the files, so the files stay
   useful in any other player and nothing is lost if the database is.

3. **One file for the database.** A `.turnip` file is just a
   [vsql](https://github.com/elliotchance/vsql) database, so it can be opened
   and queried with the vsql tools as well.

## Status

turnip is at the very beginning. What works:

- `turnip init` creates a new database.
- `turnip sync` scans files and directories for audio files and adds them to
  the database, with the tracks from their cue sheets.
- `turnip mixes`, `turnip tracks`, `turnip artists`,
  `turnip groupings`, `turnip genres` and `turnip labels` list what is in the
  database with a query, which is SQL.
- `turnip mixes` can also set the fields of the mixes, which writes the tags of
  their files.
- `turnip fields` shows the fields that a query can use.
- `turnip app` starts the web app, which lists the same things with the same
  queries, in tabs that can be added and removed.
- `turnip view` lists what a view of the app has, and `turnip views` lists,
  adds, changes and removes the views.
- `turnip import` keeps the page of the tracklist of a mix on 1001Tracklists
  and reads the fields from it, again whenever it's needed.
- `turnip likes` loves the tracks that are liked on the kept pages of the
  tracklists.
- `turnip organize` moves the files of the mixes into a directory, by their
  fields, and `-organize` does it as the fields are set.
- `turnip settings` lists and changes the settings.
- `turnip search` finds mixes by any part of their artist and title.
- `turnip stats` shows the totals of everything in the database.

## Requirements

- [V](https://vlang.io)
- [vsql](https://github.com/elliotchance/vsql). The version is pinned in `v.mod`
  (and `v.mod.lock`), so install it by running `v install` in this directory.
- `ffprobe` and `ffmpeg` (of [FFmpeg](https://ffmpeg.org)) must be in the
  `PATH`. `ffprobe` is used to read the tags and audio properties of the files,
  and `ffmpeg` to make their cover art smaller. The ID3 frames that it doesn't
  report (such as the `GRP1` grouping of Apple Music) are read by turnip
  itself, as is the cover art of an ID3 tag (`APIC`): `ffmpeg` reads the whole
  of an audio file to find it, which takes seconds for a long mix. `ffmpeg`
  still reads the cover art of other files, such as `.m4a`.

## Build

```sh
v -o turnip .
```

The tests are run with `v test .`. The ones that write audio files do it to
copies of the tiny MP3 files of `testdata` (a fifth of a second of silence each,
with a tag of ID3v2.4, of ID3v2.3 and without one), and they need `ffprobe` as
`turnip sync` does.

## Usage

Every command takes `-v` (or `--verbose`), which prints the SQL statements that
it runs on the database to stderr, with how long each took, its parameters and
its error (if it had one). The time is broken down into the parts of at least
1ms: parsing, waiting for locks, waiting for the disk and `SLEEP`, and the rest
is the execution. A statement that took less than 0.01s without its wait for the
disk is not printed, since it's not worth optimizing. With `turnip -v app`, the
commands that the app runs print theirs too:

```
[sql 0.330s = 0.309s exec + 0.021s disk] SELECT mix_id FROM mixes WHERE mix_id = '1114c6f7' ORDER BY mix_grouping = '', ...
[sql 0.011s] SELECT version FROM turnip
```

It also prints each file that is written (its tags, its cue sheet or its cover
art) or moved, with how long that took:

```
[file 0.412s] tags /Volumes/Music/Mixes/Colorcast/2026/2026-10-15 Sound Quelle - Colorcast 291.mp3
[file 0.003s] cue /Volumes/Music/Mixes/Colorcast/2026/2026-10-15 Sound Quelle - Colorcast 291.cue
[file 0.051s] moved /Downloads/colorcast-291.mp3 to /Volumes/Music/Mixes/Colorcast/2026/2026-10-15 Sound Quelle - Colorcast 291.mp3
```

### turnip init

```sh
turnip init [path]
```

Creates a new database. Without `path` it creates `db.turnip` in the current
directory. It's an error if the file already exists. A database that was made
by an older turnip is upgraded when it's opened (see [Database](#database)).

The new database has a view for each tab of the [app](#turnip-app).

### turnip sync

```sh
turnip sync [--db path] [-force] [-remove] [-dry-run] [-organize] [path...]
```

Scans each `path` (a file, or a directory that's scanned recursively) for audio
files and adds them to the database. Without a `path` the root directory of the
[settings](#turnip-settings) is scanned, and it's an error if that isn't set. A file that's already in the database is only read again if its
modified time has changed, so it's cheap to run again. `--force` reads every
file again regardless.

The cover art of each file is read as well. It's made smaller to fit in 256x256
if it's larger than that, and the same cover art of several files is only kept
once. The format, size and dimensions of the cover art as it is in the file are
kept on the mix.

Each `path` is done in two passes. The first is the audio files. The second is
the cue sheets (`.cue`): for each one, if the audio file that it points to
exists and is in the database, the cue sheet is recorded for that file and its
tracklist is loaded, which replaces the tracklist of its file. A cue sheet that
was loaded before is skipped if its modified time is the same as it was then
(`cue_modified_time`), which is the only way that a sync knows a cue sheet has
changed, unless its audio file was read again. `--force` loads every cue sheet
again, such as after changing the label settings. The text of the tracklist of each mix is written at the
end (everything else that is calculated from other rows, such as how many mixes
an artist has, is calculated whenever it's queried, see
[Database](#database)).

The last step of a sync is a `VACUUM`, which keeps the database file small.

With `-organize` the files that the sync added or updated are then moved to
where they go in the root directory, as [turnip organize](#turnip-organize)
does (the others aren't). It's an error before anything is synced if the root
directory isn't set.

`sync` only adds and updates, so a file that has been moved or removed stays in
the database, unless `-remove` is used. Then the mixes in the paths that are
synced whose files don't exist any more are removed, with their tracklists,
listens and addresses (the tracks and the names stay). A mix that isn't in the
paths isn't removed, as its file may only be somewhere that isn't there now
(such as a drive that isn't plugged in).

`-dry-run` only shows what would be added, updated, read (the cue sheets) and
removed, and nothing is changed.

```sh
turnip sync -remove -dry-run
```

The database is `db.turnip` in the current directory, unless `--db` is used.

```sh
turnip init
turnip sync ~/Downloads/mixes
```

### Queries

Everything is listed with a query, which is SQL. It's run on the database as
it's written (by [vsql](https://github.com/elliotchance/vsql)), so anything that
is a `SELECT` there works: `WHERE`, `ORDER BY`, `GROUP BY`, functions, joins and
so on.

```sh
turnip mixes "SELECT mix_artist, mix_title, mix_duration FROM mixes WHERE mix_artist LIKE '%Above%' ORDER BY mix_duration DESC"
```

```text
MIX_ARTIST      MIX_TITLE          MIX_DURATION
Above & Beyond  Group Therapy 699       2:01:00
Above & Beyond  Group Therapy 697       2:00:00
```

There is a type of thing for each table that is listed, and each has a command
with its name:

| Type         | Command             | A row is                                    |
| ------------ | ------------------- | ------------------------------------------- |
| `genres`     | `turnip genres`     | A genre of the mixes                        |
| `groupings`  | `turnip groupings`  | A grouping of the mixes, such as a radio show |
| `artists`    | `turnip artists`    | An artist of a mix or of a track            |
| `labels`     | `turnip labels`     | A label of the tracks                       |
| `mixes`      | `turnip mixes`      | A mix, which is an audio file               |
| `tracks`     | `turnip tracks`     | A track, which can be in several mixes      |

```sh
turnip <type> [--db path] [query]
```

A tracklist isn't a type of its own: it's what links a mix to its tracks, in the
order they are played (see the `tracklists_data` table in
[Database](#database)). The tracks of a mix and the mixes of a track are listed
with a subquery of it:

```sh
turnip tracks "track_id IN (SELECT x.track_id FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path WHERE m.id = '1421cbc5')"
turnip mixes "mix_path IN (SELECT mix_path FROM tracklists_data WHERE track_id = '3c6d86e6')"
```

Every field starts with what it is of, so that no two types have a field of the
same name and a query that joins them (or a subquery of another type) can't mix
them up: `mix_title` is the title of a mix and `track_title` the title of a
track, `artist_name` is the name of an artist, and so on.

| Type         | Its fields start with |
| ------------ | --------------------- |
| `genres`     | `genre_`              |
| `groupings`  | `grouping_`           |
| `artists`    | `artist_`             |
| `labels`     | `label_`              |
| `mixes`      | `mix_`                |
| `tracks`     | `track_`              |

The arguments that set fields (such as `-set-title`) don't have it, as they are
only of one type. The variables of a file name do (such as `${mix_title}`), as
they are the fields of the view of the mixes.

- Without a query (or with an empty one), the command lists all of them with
  the usual fields of the type, in its usual order.
- A query that starts with `SELECT` (or `WITH`) is run as it is. That is how
  to choose the fields or the order.
- Anything else is an expression, which only the rows that it's true of are
  listed by, with the usual fields and order: it's the `WHERE` of the usual
  query, so it's written without `WHERE` (`turnip mixes "WHERE mix_loved"` is
  an error that says so). The arguments are joined with spaces, so the quotes
  are only needed for the shell.

```sh
turnip mixes "mix_date >= '2026' AND mix_genre LIKE '%Progressive%'"
turnip tracks "SELECT track_artist, track_title, track_mix_count FROM tracks WHERE track_mix_count > 1 ORDER BY track_mix_count DESC"
turnip mixes mix_loved
```

What sets fields (see [Setting fields](#setting-fields)), removes rows or
organizes the files only needs which rows the query lists, so an expression is
enough there, but a `SELECT` works too, whatever columns it has (it's run with
only the key of the type, such as `mix_id`, in place of them). One whose rows
aren't one of the type each (with `DISTINCT` or `GROUP BY`) has to select the
key.

Only a query that reads is run, so nothing can be changed with one. The type of
the command is what decides how the values are shown: a duration is seconds in
the database and `H:MM:SS` when it's listed, a size is bytes and is listed as
`MB` or `GB`, and what is loved is a ♥. A column that isn't a field of the type
(such as `COUNT(*)`) is shown as it is, except that one whose name ends with
`duration` is a duration, such as `SUM(file_duration) AS total_duration`.

Some things to know:

- This is SQL, so text is in single quotes, and `=` and `LIKE` match the case.
  Use `LOWER(mix_artist) LIKE '%above%'` to ignore it.
- Nothing is `NULL`. What a mix doesn't have is empty text (or `0` for a
  number, or false), so the mixes without a genre are `mix_genre = ''`.
- A mix can have several genres, which `mix_genre` has between commas, such as
  `Trance, Progressive House`. The mixes that have one of them (whatever the
  others are) are
  `mix_path IN (SELECT mix_path FROM mix_genres WHERE genre_key = 'trance')`,
  which is what the links of the app use.
- The date of a mix is `mix_date`, and where a track starts in a mix is the
  `start_time` of its row of `tracklists_data`.
- `GROUPING` is a word of SQL, but no field is named only that (the grouping of
  a mix is `mix_grouping`). The `grouping` column of the tables of the database
  is, so turnip puts it in quotes for the database (`"GROUPING"`) and a query
  has it as any other name. Only another tool that opens the database (such as
  the vsql ones) needs the quotes.
- A date is text (`YYYY`, `YYYY-MM` or `YYYY-MM-DD`), which compares in order:
  `mix_date >= '2026'` is from 1 Jan 2026, and
  `mix_date LIKE '2010-05%'` is May 2010.

### turnip fields

```sh
turnip fields [--db path] [type]
turnip <type> -help
```

Shows the fields of a type that a query can use (in the order of their names),
and the query that the command of the type runs without one. Without a type it
shows them for every type. The help of the command of a type (such as
`turnip mixes -help`) has the same after its usage, and the
[app](#turnip-app) shows them for each tab.

```text
The fields of mixes:

FIELD               TYPE       SET                ID3   DESCRIPTION
mix_album           text       -set-album         TALB  The album.
mix_album_artist    text       -set-album-artist  TPE2  The album artist.
mix_artist          name       -set-artist        TPE1  The artist.
mix_bit_rate        number                              The bits per second.
mix_comment         textbox    -set-comment       COMM  The comment.
mix_cover           cover      -set-cover         APIC  Its cover art, as the ID of its cover in the covers table, which is a small copy of it. The app shows the image. It is set to an image (a JPEG or a PNG, or another that is made a JPEG, such as a WebP) from a file or an address, such as -set-cover=~/art.jpg, which is written to the file, and an empty value removes it.
mix_loved           heart      -set-loved               If it is loved. This only exists in the database. In the app it is a heart that sets it.
mix_audio_modified_time timestamp                        When the audio file was last changed, in seconds since 1970, which is shown as a local date and time.
...

Without a query it is:

  SELECT mix_loved, mix_id, mix_grouping, mix_track_number, mix_artist, mix_title, mix_date, mix_genre, mix_duration, mix_track_count, mix_listened_time
  FROM mixes
  ORDER BY mix_grouping = '', mix_grouping, mix_date, mix_track_number, mix_title
```

`SET` is the argument that sets the field (see
[Setting fields](#setting-fields)), which is empty for a field that can't be
set. `ID3` is the frame of the ID3v2 tag of the audio file that the field is
read from and written to, which only some fields of a mix have. An M4A file has
the same fields as items of its MP4 tag instead (see [MP4 files](#mp4-files)).

`TYPE` is how the field is shown and what it can be, which is not the type of
its column:

| Type             | What it is                                                        |
| ---------------- | ----------------------------------------------------------------- |
| `text`           | Text of one line                                                  |
| `textbox`        | Text that can be several lines, which are one line where it's listed |
| `name`           | Text that says so when there is none, such as a track that isn't known |
| `version`        | The version of a track, such as the remix                         |
| `number`         | A number                                                          |
| `date`           | `YYYY`, `YYYY-MM` or `YYYY-MM-DD`                                 |
| `timestamp`      | Seconds since 1970, which are shown as a local date and time      |
| `duration`       | Seconds, which are shown as `H:MM:SS`                             |
| `size`           | Bytes, which are shown as `MB` or `GB`                            |
| `heart`          | True or false, which is a heart                                   |
| `tick`           | True or false, which is a tick                                    |
| `cover`          | The ID of a cover, which the app shows as its image               |
| `id`             | An ID, which the app doesn't show                                 |
| `labels`         | Labels with ` / ` between them, which the app shows as links      |
| `urls`           | Addresses with one on each line, which the app shows as links     |

All of this is the `fields` table of the database (see [Database](#database)),
which is where the commands and the app have it from. Before there is a
database, they are the fields that a new one would have.

The fields of a type are the columns of its table, so the same query works with
the vsql tools. What would need another table is kept in the table itself (such
as `artist_mix_count` of an artist, or `track_mix_count` of a track), so that a
query doesn't need a join.

### turnip mixes

```sh
turnip mixes [--db path] [query] [-set-FIELD=value...]
```

Lists the mixes, one per line. Each line describes the mix rather than the file
that it's in:

```text
   MIX_ID    MIX_GROUPING  MIX_TRACK_NUMBER  MIX_ARTIST    MIX_TITLE                MIX_DATE  MIX_GENRE            MIX_DURATION  MIX_TRACK_COUNT  MIX_LISTENED_TIME
   1cc2c983  Colorcast                  291  Sound Quelle  Colorcast 291            2026              Melodic Progressive       0:56:00                   2026-10-27
♥  1eed0da5  Colorcast                  292  Jack Willard  Colorcast 292            2026              Melodic Progressive       1:04:00
   1d669315                               1  Sophie Sugar  2010-05-07 Symphony #10  2010-05-07        Mixes/Symphony            1:00:00               13
```

A sync gives a mix its date (`mix_date`) in order:

1. The date of the file, if it's a day (YYYY-MM-DD).
2. A day in the title, such as `2026-10-15` of `Colorcast 291 2026-10-15` (it
   can also be `2026.10.15` or `2026/10/15`). If it has more than one, it's the
   one furthest right.
3. A day in where the file is, such as `2026-10-15` of
   `~/Mixes/2026-10-15 Colorcast 291.mp3`, which is also the one furthest
   right.
4. The date of the file, which can be only a year or a month.

`mix_id` is a short random ID that turnip gives to each mix when it's first added.
It never changes (also when the file is synced again), so it can be used to
refer to the mix later, such as `turnip mixes "mix_id = '1cc2c983'"`.
`mix_name` is the name of the mix, such as `Colorcast 291: Guest Mix`, which is
usually its source, its episode and any subtitle. It only exists in the
database: a sync gives a mix without one its title without the date that it
takes from the title (see above), wherever it is (such as `Colorcast 291` of
`Colorcast 291 2026-10-15`, `Symphony #10` of `2010-05-07 Symphony #10`, or
`Live - Amsterdam` of `Live - 2016-09-24 - Amsterdam`), and keeps it after that. A
tracklist from 1001Tracklists sets it too (see `${import_name}`).
`mix_display_name` is what the mix is shown as: its name, or else its title, or
else where its file is.

The first hex digit of every ID says what it is the ID of, so an ID on its own
says where to look for it:

| First digit | ID of                                                                      |
| ----------- | -------------------------------------------------------------------------- |
| `1`         | A mix                                                                      |
| `3`         | A track                                                                    |
| `4`         | A cover                                                                    |
| `5`         | A view (a tab of the app)                                                  |

The usual order is by grouping, date, track number and then title. The mixes
without a grouping are last. `mix_track_count` is how many tracks the mix has
from its cue sheet, and it's `0` for a mix without one. `mix_listened_time` is
the date the mix was last listened to (in local time, empty if it never was),
`mix_listened_count` is
how many times, and `mix_listened` is if it ever was (`NOT mix_listened`
is what is still to be listened to), which is listed as a ✓.

`mix_track_number` and `mix_disc_number` are the numbers of the track and the
disc from the tags of the file, and `mix_track_total` and `mix_disc_total` are
how many of them the tags say there are (the `12` of `5/12`).
`mix_track_count` is something else: how many tracks are in the tracklist of
the mix.

`mix_cover_format`, `mix_cover_size`, `mix_cover_width` and `mix_cover_height`
are of the cover art as it is in the file. `mix_cover` is the small copy of
it that turnip keeps (see [Database](#database)).

Every type has `loved` (such as `mix_loved`), which is if it's loved:
`mix_loved` is the mixes that are loved and `NOT mix_loved` the
ones that aren't. Love only exists in the database (it's not read
from or written to the files), and `turnip sync` keeps it. It can be set for any
type (see [Setting fields](#setting-fields)).

Every type has `added_time` and `modified_time` (such as `mix_added_time` and
`mix_modified_time`), which are when it was added to the database and when it was
last changed in it (by a sync, or by setting a field), as the local date and
time such as `2026-12-06 19:50:32`. They compare in order as text, so
`mix_added_time >= '2026-12'` is the mixes that were added since December
2026. A sync that reads a file again changes its `modified_time`.

Every type also has `url_count` and `urls` (such as `mix_url_count` and
`mix_urls`), which are the addresses that it has (such as the page of an
artist, or where a mix is from): how many, and all of them with one on each
line. They're calculated from the tables of addresses (see
[Database](#database)), so `mix_url_count > 0` is the mixes that have
any.

Every count of mixes or tracks (other than `url_count`) has a duration next to
it, which is how long what it counts is together, in seconds (shown as H:MM:SS),
such as `grouping_mix_duration` for `grouping_mix_count`. A duration of mixes
adds up how long the mixes are (`mix_listened_duration` is the duration of the
mix for each listen), and a duration of tracks adds up how long the tracks play
for in the tracklists, where a track in several of them is added for each one
(`mix_track_duration` is from the start of the first track to the end of the
mix). `track_mix_duration` is how long the mixes that have the track are. So
`SELECT grouping_name, grouping_listened_duration FROM groupings ORDER BY
grouping_listened_duration DESC` is the groupings that have been listened to
the longest. They're only calculated when a query selects them.

#### Removing

`-remove` removes what the query lists from the database, after it lists them.
It can't be with `-set-`, and nothing is removed if any of it can't be. It needs
a query, so that an empty one (such as a shell variable that isn't set) can't
remove everything; `TRUE` is all of them.

- A mix is removed with its tracklist, its listens and its addresses. Its file
  is not touched, so a sync adds a file that still exists again (with a new ID).
- A track (with its labels), an artist, a label, a grouping or a genre is removed with its
  addresses, but only if no mix or track has it, as a sync would add it again.
  To take a name off of the mixes that have it, set them to another one first.

A track is taken out of the tracklist of a mix by setting the tracklist of the
mix without it (see [Tracklist](#tracklist)), such as on the edit page of the
mix, rather than with `-remove`.

```sh
turnip mixes "mix_path LIKE '/Volumes/Old/%'" -remove
turnip artists "artist_mix_count = 0 AND artist_track_count = 0" -remove
```

#### Setting fields

An argument of `-set-FIELD=VALUE` sets a field of every mix that the query lists,
and then lists them as they are after it. It needs a query, so that an empty one
(such as a shell variable that isn't set) can't change every mix; the query
`TRUE` sets it for all of them:

```sh
turnip mixes "mix_artist LIKE '%Above%' AND mix_title LIKE '%69%'" -set-loved=true
```

```text
   MIX_ID    MIX_GROUPING  MIX_TRACK_NUMBER  MIX_ARTIST      MIX_TITLE          MIX_DATE  MIX_GENRE  MIX_DURATION  MIX_TRACK_COUNT  MIX_LISTENED_TIME
♥  1f33ebba                             697  Above & Beyond  Group Therapy 697  2026              Trance          2:00:00
♥  1f7a601a                             698  Above & Beyond  Group Therapy 698  2026              Trance          2:00:00
♥  1c04acda                             699  Above & Beyond  Group Therapy 699  2026              Trance          2:01:00

3 mixes changed
```

A query that is a `SELECT` has to select the `mix_id` of the mixes, as that is
what says which ones to set.

As each mix has its file written, how far it is is printed to stderr as a bar,
with how many are done and how long the rest will take (and how long it took at
the end):

```text
Updating [██████░░░░░░░░░░░░░░░░░░] 3/15 20% 0:00:12 left
```

In a terminal it's one line that changes, and otherwise it's a line for each.
The app runs the same command and reads these lines to show its own progress. A save
in the app runs once: the button only sends the form once, and reloading the
page of a save (or going back to it) says that it was already saved rather than
saving again.

Several fields can be set at once, and a value that is empty removes the field.
A field is set by its name in a query without what it starts with (`-set-title`
sets `mix_title`), and `turnip mixes -help` says which can be set. A dash is the
same as an underscore:

| Field           | Value                                 | Where it's set | ID3v2 frame                                    |
| --------------- | ------------------------------------- | -------------- | ---------------------------------------------- |
| `loved`         | `true` or `false` (or `yes` and `no`) | The database   |                                                |
| `listened`      | `true`, `YYYY-MM-DD`, `undo` or `false` (below) | The database |                                       |
| `name`          | Text, such as `Colorcast 291: Guest Mix` | The database |                                              |
| `episode`       | Text, such as `291`                   | The database   |                                                |
| `location`      | Text, such as `Ziggo Dome Amsterdam, Netherlands` | The database |                                    |
| `grouping`      | Text                                  | The audio file | `GRP1`, or `TIT1` if the file only has that    |
| `track_number`  | A number, or `5/12` with its total    | The audio file | The number of `TRCK`                           |
| `track_total`   | A number                              | The audio file | The total of `TRCK`                            |
| `disc_number`   | A number, or `1/2` with its total     | The audio file | The number of `TPOS`                           |
| `disc_total`    | A number                              | The audio file | The total of `TPOS`                            |
| `artist`        | Text                                  | The audio file | `TPE1`                                         |
| `album_artist`  | Text                                  | The audio file | `TPE2`                                         |
| `title`         | Text                                  | The audio file | `TIT2`                                         |
| `album`         | Text                                  | The audio file | `TALB`                                         |
| `date`  | `YYYY`, `YYYY-MM` or `YYYY-MM-DD`     | The audio file | `TDRC` in ID3v2.4, `TYER` and `TDAT` in ID3v2.3 |
| `genre`         | Genres, one per line or between commas | The audio file | `TCON`, with a value for each genre in ID3v2.4 (between commas in ID3v2.3) |
| `comment`       | Text                                  | The audio file | The `COMM` that has no description             |
| `composer`      | Text                                  | The audio file | `TCOM`                                         |
| `cover`         | An image file or an `http(s)` address | The audio file | `APIC` (the only one, as the front cover)      |
| `tracklist`     | A tracklist (below)                   | The cue sheet  |                                                |
| `urls`          | Addresses, one per line               | The database, and the cue sheet | `REM URL` in the cue sheet      |

`cover` is set to an image, from a file (which can start with `~`) or an
address that is downloaded, such as `-set-cover=https://example.com/art.jpg`.
A JPEG or a PNG is written into the file as it is, as its only picture. Any
other image that FFmpeg can read (such as a WebP, an AVIF or a GIF) is made a
JPEG first (or a PNG, when it can be see-through), as a JPEG or a PNG is what
players can show from the tags. An empty value removes it. It's read once, however
many mixes are set.

`genre` is one or more genres, on lines of their own or between commas, so
these are the same:

```sh
turnip mixes "mix_id = '1a2b3c4d'" -set-genre='Trance, Progressive House'
turnip mixes "mix_id = '1a2b3c4d'" -set-genre=$'Trance\nProgressive House'
```

How they are written to the file is a setting (see
[turnip settings](#turnip-settings), `-set-genre-tags`), and at first an ID3v2.4
tag and an MP4 have each genre as a value of its own, which is how they are
read again (ffprobe only says the first of them). ID3v2.3 has no way to
have several, so they are written as one value with commas between them, which
is how they are read again too. A sync splits any genre of a file at `, ` and
` / `. A
FLAC or Ogg file can have the genre tag several times, which are each a genre.

`loved`, `name`, `episode` and `location` only exist in the database, so setting them
doesn't change the audio files. `episode` is the episode of the mix in its
grouping (such as the radio show), which can be any text, such as `291` or
`1000a`. `location` is where it was played, which is any text.

`listened` changes the listens of the mix, which are rows of the `listened`
table with the time of each. A mix that has any is `listened`, and how many it
has is its `listened_count`:

- `true` (or `yes`) adds a listen now.
- A date, such as `2026-12-20`, adds a listen on that day, which can't be in the
  future.
- `undo` removes the last listen, by when it was (not when it was added).
- `false` (or `no`) removes all of them, with their dates.

Removing a listen from a mix that has none changes nothing.

The other types are set in the same way, with the command of the type. The
query has to select what says which rows to set, which is the name of a genre,
grouping, artist or label (such as `artist_name`) and the ID of a track
(`track_id`):

```sh
turnip artists "artist_name = 'Above & Beyond'" -set-loved=true
turnip groupings "grouping_name = 'ASOT'" -set-name='A State of Trance' -set-notes='Weekly'
turnip genres "genre_name LIKE '%Trance%'" -set-loved=false
```

| Type                                   | Field    | Where it's set                              |
| -------------------------------------- | -------- | ------------------------------------------- |
| All of them                            | `loved`  | The database                                |
| `tracks`                               | `urls`   | The database, and the cue sheets of its mixes |
| `groupings`, `genres`, `artists`, `labels` | `urls` | The database                              |
| `groupings`, `artists`, `labels`       | `notes`  | The database                                |
| `groupings`, `genres`, `artists`       | `name`   | The audio files of its mixes, and its row   |
| `labels`                               | `name`   | The cue sheets of its tracks, and its row   |
| `tracks`                               | `labels` | The cue sheets of its mixes, and the database |

`urls` and `labels` are one per line, and each one then has those and no
others: an empty line (and one that is there already) is left out, so an empty
value removes them all. What it had already stays as it was, such as the notes of
an address. A label is without its case, and a new one is added to the labels. A
label that a track no longer has stays a label.

What a cue sheet has is written to it, as a tag is written to the audio file:
the labels of a track and the addresses of a mix and of a track. Whatever
changes them writes every cue sheet that has them: setting them, setting a
tracklist (which can give its tracks other labels), and giving a label another
name. Each cue sheet is written with its tracklist as it is (see
[Tracklist](#tracklist)), and then read back, and one that would be the same
isn't written. A mix without a cue sheet only has its addresses in the
database, and so do the addresses of the other types:

```sh
turnip tracks "track_id = '3a1b2c3d'" -set-labels=$'Armada\nArmind'
turnip artists "artist_name = 'Aly & Fila'" -set-urls='https://alyandfila.com'
```

A name is from the audio files, so setting it is setting that field of the
mixes that have it: `grouping` for a grouping, `genre` for a genre, and for an
artist `artist` and `album_artist`, each where the mix has
the name (without its case). Only that field is written to those files, as
`turnip mixes -set-…` does, and then they are synced. An empty name removes it
from the mixes. A mix that has several genres keeps the others, and has the new
name in place of the one that is renamed.

The row of the name becomes the row of the new name, so what only the database
has of it stays with it (if it's loved, its notes and its addresses). There are
times that it can't, and then the mixes have the new name and the row stays as
it is, without them:

- When there is a row for the new name already. The mixes are then of that one,
  which is how two are made one.
- When the name is removed, as the mixes then have none.
- For the one without a name (which is blank), which gives a name to the mixes
  that have none.
- For an artist that tracks have, as those are from the cue sheets, which are
  not written.

The other fields of a track are from the cue sheets, so they can't be set.
Where a track starts in a mix and its comment there are set with the tracklist
of the mix (see [Tracklist](#tracklist)). A track is loved as a track, not in
a mix of its own.

The others are from the audio file, and the database only ever has what the
file has. So they are written to the tag of the file first, and then the file is
synced to read them back:

```sh
turnip mixes "mix_id = '1f7a601a'" -set-title="Group Therapy 698 !" -set-composer=Anjunabeats
```

```text
[1/1] updated /Users/me/mixes/Above & Beyond - Group Therapy 698.mp3
   ID        GROUPING  TRACK_NUMBER  ARTIST          TITLE                DATE  GENRE   DURATION  TRACK_COUNT  LISTENED_TIME
♥  1f7a601a                     698  Above & Beyond  Group Therapy 698 !  2026          Trance   2:00:00

1 mix changed
```

Only the frames of those fields are changed in the ID3v2 tag: the audio, the
cover art and every other frame are kept as they are, and so is what only the
database has (the ID, if it's loved, the listens and the tracklist). All of the
fields of a file are written at once. When the tag has room for them only the tag is
written, and otherwise the whole file is written again with a larger tag.

#### MP4 files

The tags of an M4A file (or `.m4b`, `.mp4`) are written in the same way, as the
items of its MP4 tag (`moov/udta/meta/ilst`):

| Field          | Item   |
|----------------|--------|
| `title`        | `©nam` |
| `artist`       | `©ART` |
| `album_artist` | `aART` |
| `album`        | `©alb` |
| `genre`        | `©gen`, with a value for each genre (and `gnre`, a genre by number, is removed) |
| `composer`     | `©wrt` |
| `comment`      | `©cmt` |
| `grouping`     | `©grp` |
| `date`         | `©day` |
| `track_number`, `track_total` | `trkn` |
| `disc_number`, `disc_total`   | `disk` |
| `cover`        | `covr` |

Only those items are changed: the audio and every other item are kept as they
are. The audio is after the tag in most M4A files, and the tag says where it
is, so the tag is written in place when it fits in the padding that the file
has (programs such as iTunes leave some), and otherwise the whole file is
written again with the audio moved (and where it is in the tag with it), with
padding for the next time. A file whose tag is after its audio always has the
tag written in place. Fragmented MP4 files can't be written.

The cover art of an M4A file is its `covr`, which turnip reads itself (not with
`ffmpeg`, which can find another picture first, such as an image of its
chapters).

The mixes are set one at a time, and each is all of it or none of it:

1. Every field and value is checked before anything is changed, so a field that
   can't be set or a mix that isn't there changes nothing.
2. The file of the mix is written, which is not at all if any of its tags can't
   be.
3. The database is changed in one transaction: the file is read back, and what
   only the database has (`loved` and the listens) is set with it.

If the file of a mix can't be written or read back, that mix is not changed in
the database (also not what only the database has of it), and it stops there:
the mixes after it are not changed, in their files or in the database. The mixes
before it stay changed, and the error says which file it was and how many were
changed. The same is so when a name of another type is set (below): the mixes
before the file have the new name, and its row is not renamed, as there are
still mixes of it.

Some things to know about the fields:

- The number and the total of the track are one frame (`5/12`), and so are the
  ones of the disc. Setting one of them keeps the other, and a total can't be
  set (or left) without its number. `-set-track-total` is the same as
  `-set-track_total`.
- A date in an ID3v2.3 tag is a year or a day, so `YYYY-MM` is refused for those
  files. Setting the date also removes a time of day (`TIME`) from the tag.
- A file can have other comments that have a description, which are for the
  programs that wrote them. They are kept.
- With several mixes, each file is written in turn. If one can't be written, the
  ones before it have been and the rest have not.

The fields can only be written to a file that starts with an ID3v2.3 or ID3v2.4
tag, which is most MP3 files. Other files, and the rare tags with an extended
header, a footer or unsynchronisation, are refused and not changed.

What can't be set is the ID, path and duration of a mix, and its cover art.

##### Tracklist

The `tracklist` of a mix is its tracks as text, one per line:

```text
[H:MM:SS] #. Artist - Title (Version) [Label] {Comment}
```

```text
[0:00:00] 1. Symphony - Intro
[0:12:00] 2. Yenn - Monzen (Stoneface & Terminal Remix) [Armind] {Tune of the Week}
3. Joel Gershom - Purple Sunset (Dallaz Project Remix)
[0:09:45] 4. Iva Vanevski & Saturn 6 - Dream of You
```

- The time is where the track starts. A track whose time isn't known has none,
  and its time is estimated (see below). An estimated time is written with a
  `~`, such as `[~0:05:30]`, so every track shows a time. It's only an
  estimate, so it's estimated again when the tracklist is saved. When any are
  estimated, the times that are known have a space in the same place, such as
  `[ 0:05:30]`, so that they all line up. Replacing the `~` with a space (or
  taking it out) makes it a time that is known.
- The number is only to read it. The tracks are numbered from 1 in their order
  whatever the numbers are, and it can be left out. It's written with zeros in
  front of it to be as many digits as the last one, such as `01.` to `12.`, so
  that the tracks line up.
- ` - ` is between the artist and the title, so a `-` can be anywhere else. A
  ` - ` in a name is written ` \- `.
- The title can have parentheses, but only the last ones at its end are the
  version. The version, the label and the comment are each left out without
  one. The version comes first, and the label and the comment can be in either
  order after it, but they are always written with the label first.
- A `\` makes the character after it only that character, such as a title that
  ends in `\)` that isn't a version, and `\\` is a `\`.
- An artist or a title that isn't known is `ID`.
- A track is the same track wherever its artist, title and version are (in any
  case). Setting a tracklist where a line has a different artist, title or
  version from the track at its place edits that track, so it keeps its love
  and its addresses (its labels are the ones of the line). The place of each
  line is found by lining up the new tracklist with the old one, not by the
  numbers, as lines can be added or removed before it (such as an intro): a
  line is at the place of an old track that is alike (most of the words of the
  artist and the title), or else one that starts within a minute of it (such as
  an ID that is now named), or else, without times, one that is between the
  same tracks that are lined up around it. A track that only
  this mix has is renamed. One that other mixes have stays as it is for them,
  and the new track gets what it had. It's not an edit when the new name is a
  track there already, when the old track is still in another line (it moved),
  or when the old artist or title is `ID`.

On the edit page of a mix, the tracklist is in color: the time (which is gray if
it's estimated), the number, the artist, the version, the label and the comment.
A line that can't be read, so that it can't be saved, is red. A track that is loved ends
with `#love` there, which is only shown and isn't part of the text that is set.
While it's edited, what differs from what it is now is highlighted, and under it
are the tracks that changed, as they were and as they are now, with the ones that
were added or removed. Clicking one goes to it. Each track is compared to the
same one (by its name, or else its time) wherever it is, so adding one doesn't
change the ones after it. "Show all lines" also lists the tracks that are the
same, with their numbers before and after, to see if the tracks are lined up.

Setting it replaces the tracks of the mix by writing its cue sheet, which is
then read back (as setting a tag writes the file). A mix without a cue sheet
gets one next to its file, with the same name. It starts with when turnip wrote
it, and then what it has of the mix: its `REM GENRE`, `REM DATE`, a `REM URL`
for each address, `PERFORMER` (the artist) and `TITLE`, from the tags of the
mix. These replace the ones it had, and one that the mix doesn't have is left
out. The rest of what a cue sheet has before its tracks (such as its `FILE`) is
kept:

```text
REM Generated by https://github.com/elliotchance/turnip
REM Generated on 2026-12-06T22:55:18.433Z
REM GENRE "Trance"
REM DATE "2010-05-07"
REM URL "https://www.1001tracklists.com/tracklist/1x2y3z/"
PERFORMER "Sophie Sugar"
TITLE "2010-05-07 Symphony #10"
FILE "2010-05-07 Sophie Sugar - Symphony #10.mp3" MP3
  TRACK 02 AUDIO
    TITLE "Monzen (Stoneface & Terminal Remix) [Armind] {Tune of the Week}"
    REM LABEL "Armind"
    REM COMMENT "Tune of the Week"
    REM URL "https://www.beatport.com/track/monzen/123456"
    PERFORMER "Yenn"
    INDEX 01 00:12:00
  TRACK 03 AUDIO
    TITLE "Purple Sunset (Dallaz Project Remix)"
    PERFORMER "Joel Gershom"
    REM ESTIMATED
    INDEX 01 05:55:00
```

The `TITLE` of a track is written as in the text, and its comment is also
`REM COMMENT`, which is read when the title doesn't have it. A track can have
several labels, which are written in the title with ` / ` between them, such as
`[DRUMCODE / ARMADA]` (as 1001Tracklists shows them), and as a `REM LABEL` for
each, which are read when the title doesn't have them. A line of a tracklist
without a label has the labels of its track. The addresses of the mix (before
its tracks) and of each track are a `REM URL` each. Every track has an `INDEX`,
where a time that is estimated has `REM ESTIMATED`. A cue sheet of several audio
files can't be set.

A line of a cue sheet can't have several lines, so a value that has them (such
as a comment) is a `REM` for each line, which are read back together:

```text
    REM COMMENT "First line"
    REM COMMENT "Second line"
```

Where there can only be one (a `TITLE` or a `PERFORMER`), its lines are one,
with a space between them.

Setting the `artist`, `title`, `date` or `genre` of a mix with a cue
sheet writes the cue sheet too (as setting its addresses does), which is also
what renaming an artist, a grouping or a genre does. The tags are what the mix
has, so these are never read from a cue sheet.

When a cue sheet that turnip wrote (it starts with `REM Generated by
https://github.com/elliotchance/turnip`) is read, it's all that the mix and its
tracks have: their labels (see [turnip labels](#turnip-labels)) and their
addresses are the ones it has, which are none where it has none. Any other cue
sheet leaves them as the database has them, unless it has another number of
tracks than the tracklist had: then it's a new tracklist, and they are the ones
it has. Reading a cue sheet doesn't write the others that have the same tracks,
so when two that turnip wrote don't agree (such as one changed by hand), the
last that is read is what the tracks have.

Labels are read as the settings say (see [turnip settings](#turnip-settings)):
a label that is ignored is never a label of a track, and one that is a comment
(such as `[#12]`) is the comment of the track instead, which the cue sheet is
written with (`{#12}` in the title, and `REM COMMENT`) when it's read. A label
that is ignored stays in the cue sheet until it's written again. Changing
either setting also changes what the database has already, and writes the cue
sheets that have them (see [turnip settings](#turnip-settings)).

A time that isn't known is estimated as MixNerd does: evenly between the times
around it (from 0 before the first, and up to the end of the mix after the
last). Its row of `tracklists_data` has `estimated`, and the text leaves its time
out, so it's estimated again when it's set.

Setting fields never moves a file. With `-organize` (or `--organize`) the file of
each mix is moved after it is set, to where it goes in the root directory, the
same as [turnip organize](#turnip-organize) does:

```sh
turnip mixes "mix_id = '1f7a601a'" -set-artist='Above & Beyond' -organize
```

```text
[1/1] updated ~/Downloads/mixes/gt698.mp3
moved ~/Downloads/mixes/gt698.mp3
    -> /Volumes/Music/Mixes/2026/Above & Beyond - Group Therapy 698.mp3
```

It fails before anything is changed if the root directory isn't set. If a file
can't be moved (such as when a file is already where it would go), it stops
there: that mix stays changed where it was, the ones before it were changed and
moved, and the ones after it were not changed. The same flag moves the files of
the mixes when a name of another type is set (below), such as a grouping, an
artist or a genre. `-organize` can be anywhere in the command, as
`-set-` can.

### turnip tracks

```sh
turnip tracks [--db path] [query]
```

Lists the tracks, one per line. A track is an artist, a title and a version from
the cue sheets, so the same track in several mixes is listed once. They are in
the order of their artists and then their titles:

```text
TRACK_ID  TRACK_ARTIST     TRACK_TITLE   TRACK_VERSION          TRACK_MIX_COUNT
36393786  ID               ID            ID Remix                             1
3e82c1e7  7 Baltic & Ledo  Taurus        Frank Dueffel Remix                  1
3c6d86e6  Sophie Sugar     All For You                                        2
3b9f0a11  Sophie Sugar     All For You   Matt Skyer Remix                     2
```

`track_id` is a short ID that never changes for the track, so it can be used to
refer to it later. `track_mix_count` is how many mixes have the track in their
tracklist (a mix that has it more than once is counted once).

The title of a track in a cue sheet is split up:

- `track_version` is the parentheses at the end of the title, so
  `Taurus (Frank Dueffel Remix)` is the title `Taurus` and the version
  `Frank Dueffel Remix`. Cue sheets write versions in many ways, so also:
  - Versions after each other are one: `Vampire (Eximinds Remix) (Intro Edit)`
    is the version `Eximinds Remix (Intro Edit)`. Not for a mashup (a title with
    `vs.`), where only the last is the version of all of it.
  - What isn't a version after one is the comment, such as
    `Treasure (Kyau & Albert Remix) (Taken from Anjunabeats vol. 12)`.
  - Who is featured stays in the title: `Dreams (feat. Lanie Gardner)` has no
    version.
  - A version can be in square brackets, such as `Shush [Alex O'Rion Deep Dub Mix]`,
    when it ends with a word of a version (such as `Remix`, `Mix`, `Edit`,
    `Dub` or `Bootleg`). Not one in capitals (which is a label, such as
    `[REPRISE]`) or a guest mix (`Intro [Fatum Guest Mix]`).
  - Parentheses that aren't closed are a version when it ends with a word of a
    version, such as `Scorchio (Rolo Green & Jay Stephens Remix`.
  - So is what is after the last ` - `, such as
    `Sunrise (Tritonia 358) - Deniz Koyu Remix`.
- Anything in square brackets, such as `[Tune of the Week]`, is about the track
  in that mix. It's taken out of the title (and the artist) and kept as the
  notes of the track in the tracklist of the mix (the `notes` of
  `tracklists_data`).
- `ID` is what something that isn't known is written as. An artist or a title
  of `ID` is empty: it's shown as *ID* (in italics where that's possible), and
  `track_artist = ''` lists them. The same goes for a mix that has no
  artist.
- A version that starts with `ID`, such as `ID Remix`, is a version that isn't
  known. It's kept as it's written (with the *ID* in italics), because a track
  that has no version is not the same track as one with a version that isn't
  known.

```sh
turnip tracks "track_mix_count > 1"
turnip tracks "track_artist LIKE '%Aly%' AND track_version LIKE '%Dub%'"
turnip tracks "track_artist = ''"
```

The tracks of a mix, in the order they are played, and where each starts (in
seconds), are a join with `tracklists_data`:

```sh
turnip tracks "SELECT x.track_number, x.start_time, t.track_artist, t.track_title, t.track_version FROM tracks t JOIN tracklists_data x ON x.track_id = t.track_id JOIN mixes_data m ON m.path = x.mix_path WHERE m.id = '1421cbc5' ORDER BY x.track_number"
```

### turnip artists

```sh
turnip artists [--db path] [query]
```

Lists the artists, one per line, in the order of their names:

```
ARTIST_NAME     ARTIST_MIX_COUNT  ARTIST_TRACK_COUNT  ARTIST_NOTES
Above & Beyond                 7                   0
Sophie Sugar                  13                   9
Yenn                           0                   1
```

An artist is the artist or the album artist of a mix, or the artist of a track.
`artist_mix_count` is how many mixes have the artist (as either) and
`artist_track_count` is how many tracks (as `turnip tracks` lists them) do.
`artist_notes` only exists in the database.

```sh
turnip artists "SELECT artist_name, artist_mix_count FROM artists WHERE artist_mix_count > 0 ORDER BY artist_mix_count DESC"
turnip artists "artist_name LIKE '%Fila%' OR artist_track_count >= 3"
```

### turnip labels

```sh
turnip labels [--db path] [query]
```

Lists the labels of the tracks, one per line, in the order of their names. A
mix doesn't have a label: a label is of a track, which has a set of them.
Each label in the `[Label]` of its line of a tracklist is added to the set
(several are written with ` / ` between them, such as `[DRUMCODE / ARMADA]`),
once whatever its case, and a sync never removes one. So the same track in
several tracklists has the labels of all of them. They are the `track_labels`
of a track in `turnip tracks`, such as `ARMADA / DRUMCODE`:

```
LABEL_NAME   LABEL_TRACK_COUNT  LABEL_NOTES
ARMADA                      52
COLORIZE                     4
```

`label_track_count` is how many tracks have the label. `label_notes` only
exists in the database. A label that tracks have can't be removed with
`-remove`, but `-remove -force` takes it away from them first, in their cue
sheets (and the titles of their tracks) too. Giving a label that tracks have another name gives it
to those tracks, in each of their cue sheets (an empty name takes it away from
them). When the new name is a label already, the tracks have that one, and the
row of the old name stays without them.

A label is never written with the label that it's of (its parent): `[ARMIND
(ARMADA)]` in a tracklist, a cue sheet or a page of 1001Tracklists is `ARMIND`.
Tracklists that were saved before that can still have them, and

```sh
turnip labels -clean-parents [-dry-run] [--db path]
```

takes them away, in their cue sheets too. It also joins a label that ends with a
character that can't be read (`ARMIND�`) with the one without it. With
`-dry-run` it only lists what would be changed.

### turnip groupings

```sh
turnip groupings [--db path] [query]
```

Lists the groupings, one per line, in the order of their names:

```
GROUPING_NAME  GROUPING_EARLIEST_DATE  GROUPING_LATEST_DATE  GROUPING_MIX_COUNT  GROUPING_LISTENED_COUNT  GROUPING_TRACK_COUNT  GROUPING_SIZE  GROUPING_NOTES
               2010-05-07              2026                                  43                        0                   156         7.4 GB
Colorcast      2026                    2026                                   4                        4                     0       556.6 MB
```

The one with no name (which is blank) is the mixes that don't have a grouping,
which is the grouping with an empty name (`grouping_name = ''`). `grouping_earliest_date` and
`grouping_latest_date` are the first and last dates of the mixes.
`grouping_mix_count` is how many mixes have the grouping,
`grouping_listened_count` is how many of those have been listened to (a mix
that has been listened to several times is counted once), `grouping_size` is
the size of their files and `grouping_track_count` is how many tracks are in
the tracklists of those mixes (a track that is in several of them is counted
once). `grouping_notes` only exists in the database.

```sh
turnip groupings "grouping_mix_count >= 4"
turnip groupings "grouping_latest_date >= '2026'"
```

### turnip genres

```sh
turnip genres [--db path] [query]
```

Lists the genres of the mixes, one per line, in the order of their names:

```
GENRE_NAME           GENRE_MIX_COUNT  GENRE_SIZE
Melodic Progressive                4    556.6 MB
Trance                            22      4.6 GB
```

`genre_mix_count` is how many mixes have the genre, `genre_listened_count` (not
shown by default) is how many of those have been listened to (a mix that has been listened to
several times is counted once) and `genre_size` is the size of their files. The mixes that don't
have a genre are the genre with an empty name, which is blank. A mix that has
several genres (see `mix_genre`) is counted in each of them.
The case of a genre is ignored, and the first way that it was written is its
name.

```sh
turnip genres "genre_mix_count > 1"
turnip genres "genre_name LIKE '%Progressive%'"
```

### turnip app

```sh
turnip app [-db path] [-host address] [-port number]
```

Starts the web app, at <http://127.0.0.1:8080> unless `-host` or `-port` is
used (each can have one dash or two, as `-port 8081`, `--port 8081` or
`-port=8081`). Only this computer can reach the default address. Use `-host 0.0.0.0` to
let other computers on the network reach it.

Any page that the browser has open could send a request to the app, so the app
only answers one to its own address (`localhost`, `127.0.0.1` or the `-host`
that it was started with, and with `-host 0.0.0.0` the IP address of the
computer, or its name such as `studio` or `studio.local`), and only its own
pages can change anything. Other
sites can link to it, and the bookmark on 1001Tracklists can send a tracklist,
but nothing else.

The app has a tab for each view. A view is a type of thing with a query (see
[Queries](#queries)), and it shows the rows of the query the same as the command
of its type does:

| Type         | The same as         |
| ------------ | ------------------- |
| Genres       | `turnip genres`     |
| Groupings    | `turnip groupings`  |
| Artists      | `turnip artists`    |
| Labels       | `turnip labels`     |
| Mixes        | `turnip mixes`      |
| Tracks       | `turnip tracks`     |

A new database has a view of everything for each type, in that order. A view is
at `/views/<id>`, and `/` goes to the main view, which is Mixes in a new
database.

Every view has the same layout: the tabs, each with how many rows its query had
when it was last run (such as "Artists (150)"), the query, and a table of its rows. The query of a
view is always a whole `SELECT`, with its columns and its order. What is run is
as for the command of its type (see [Queries](#queries)): a `SELECT` (or `WITH`)
as it is, and anything else is an expression that is the condition of the
default query of the type (see below), which is what it becomes, so the query
shows the columns and the order that the rows have. Nothing is the default
query. A new view has the default query. It doesn't need any quotes for the shell here. It can have
several lines, the words of SQL (such as `SELECT` and `FROM`) are in color, and
Ctrl+Enter or ⌘+Enter runs it. Under the query is a bar with the buttons on the
left, and on the right how many rows there are, "Fields", which opens a list of
every field of the type with what it is (the same as
[`turnip fields`](#turnip-fields)), and "SQL functions", which links to the
[functions of vsql](https://vsql.readthedocs.io/en/latest/functions-index.html)
that a query can use.

Before the tabs is a search box, on every page. Typing in it lists the
first 10 mixes that have every word (the same as
[`turnip search`](#turnip-search)) with the words highlighted, and clicking one goes to its edit page.
Enter does nothing.

The tabs are changed in the app:

- "+" after the tabs is a menu of the types. Choosing one adds a view of that
  type and goes to it. Its query is the default query of the type, ready to be
  changed. It's named after the type, with a number if there is
  already a tab with that name (such as "Mixes 2").
- "Run" shows the rows of the query, and the query becomes the one of the view,
  so there is nothing to save. A query that doesn't run says why, and the view
  keeps the query it had. A link in a view shows the rows of its query without
  changing the view, and "Reset" goes back to the query of the view. The number
  on a tab is how many rows its query had when it was last run (or after the
  last sync, which counts every view again), so a tab isn't run until it's
  opened.
- A view shows all of the rows of its query, as `turnip mixes` (and the other
  commands) lists them. A query that should show fewer has its own `LIMIT`,
  `OFFSET` or `FETCH`, such as
  `SELECT mix_title FROM mixes ORDER BY mix_date DESC LIMIT 20`. The default
  query of each type has `LIMIT 100`, so a new tab lists the first 100. Take it
  out of the query to list all of them.
- "Bulk edit…" (such as "Bulk edit 4 mixes…", how many the query lists) opens the edit page (see [Editing](#editing)) for all of the
  rows of the query that was run.
- The current tab has a menu (▾): "Rename…" changes its name, "Duplicate" adds
  a copy of it as the tab after it (named as it is with a number, such as
  "Mixes 2") and opens it, "Set as main tab" makes it the view that `/` goes
  to, and "Close" removes the view. The first
  tab becomes the main one if it was, and the only tab can't be closed.

How a column is shown is from its name, so it depends on what the query selects.
A column is only there when the query selects it, and the columns are in the
order of the query: the cover, the heart and the tick are columns like any
other that are only shown in another way.

The columns can be changed without typing the query. Each changes the query and
shows it, as a link does, so it's kept by "Run":

- In "Fields", each field that the query has is ticked (✓), and the others have
  a + that adds them as the last column.
- Each column has a menu (▾) after its name: "Remove" takes it out of the
  query (but not the last one), "Sort ascending" and "Sort descending" make it
  the `ORDER BY` of the query (instead of the one it had), and "Move left" and
  "Move right" move it one place. A column of text also has "Is empty" and
  "Is not empty", which list what it's empty for or isn't (adding
  `mix_genre = ''` to the query, as a link does), and "Filter", where Enter adds
  `mix_genre ILIKE '%…%'` with what was typed.

They need a query that selects each column once (or `*`), so a query that starts
with `WITH` can only be sorted.

- The cover (such as `mix_cover`) is the cover art (which is served from `/covers/<id>`).
- The love (such as `mix_loved`) is a heart: ❤️ for what is loved and a faded grey ❤️ for what isn't. Clicking it
  loves it or not, by running `turnip <type> "<key> = '…'" -set-loved=…`
  in the background. That needs to know what the row is, so the heart
  can only be clicked when the query also selects the ID (`mix_id` or
  `track_id`) or the name (such as `artist_name`) of the row.
- `mix_listened` is a tick: ✅ for one that was listened to and a faded grey ✅
  for one that wasn't, with how many times it was after it (such as ✅ x3, or x0).
  Clicking a grey one adds a listen (which is now). Clicking a ✅ opens a menu
  that adds another listen (now or on a date), removes the last one, or marks it
  as not listened, which removes all of them and asks first when there are
  several. They run `turnip mixes "mix_id = '…'" -set-listened=…`. Like the heart, it can only be clicked when the
  query also selects the ID (such as `mix_id`).

  Neither reloads the page: the heart or tick changes straight away (on every
  row of the page for the same one) and the command is run in the background. If
  it fails, it goes back to how it was and says why. The rest of the page, such
  as `mix_listened_time` or `mix_listened_count`, stays as it was until the query is run
  again or the page is reloaded.
- The addresses (such as `mix_urls`) are links, with one on each line. Only an address of
  `http` or `https` is a link, and it opens in a new tab.
- An ID (such as `mix_id`) is never shown. It's the ✏️ (edit) link instead, which
  opens the page that changes the row (see below). What has a name instead of an
  ID (a genre, grouping, artist or label) has ✏️ before its columns, when the
  query selects the name (such as `artist_name`). So a query needs the ID or the
  name to have the link.
- A value (but a number other than a count) is a link that lists what has the
  same value in the same tab, a count lists what has as many (such as
  `label_track_count = 0`), such as the mixes of the same artist
  (`mix_artist = 'Sound Quelle'`), and each label of a track lists the
  tracks that have it. The link keeps the query that the tab shows, with its columns and order, and
  only adds its condition to it: `WHERE ` becomes `WHERE <condition> AND `
  (with the rest in parentheses when it has an `OR`), or the query gets a
  `WHERE` when it has none. A `WHERE true` (as the default queries have) is
  replaced by the condition. So following links narrows what is listed.
- What a value is of another type is a small arrow (↗) after it, which says the
  type when it's pointed at, and opens a new tab of that type with the same
  value. The tab is named after it (such as "Artists: Above & Beyond"), and its
  query is the default query of the type with the condition added as a link
  adds it. It goes to:
  - A field of another type, such as `track_title` in a query of the mixes that
    joins the tracks, goes to that type (the tracks with the title).
  - A name of another type goes to it: the artist and album artist of a mix and
    the artist of a track to the artist, each genre and the grouping of a mix to
    the genre and the grouping, and each label of a track to the label.
  - The name of an artist goes to their mixes and tracks, of a genre or a
    grouping to its mixes, and of a label to its tracks.
  - A count goes to what was counted, unless it's 0: the mixes and tracks of an
    artist, the tracks of a label, the mixes of a genre or a grouping, the
    tracks of the mixes of a grouping (`grouping_track_count`), the tracks of
    the tracklist of a mix (`mix_track_count`), and the mixes that have a track
    in their tracklist (`track_mix_count`). The duration of a count (such as
    `grouping_mix_duration`) goes to the same place, unless it's 0. A count
    needs the ID or the name of its row to be selected. The tracks and the mixes are found through the
    tracklists, such as
    `track_id IN (SELECT x.track_id FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path WHERE m.id = '1421cbc5')`
    for the tracks of a mix, `m.grouping_key = 'colorcast'` (the name in lower
    case) in place of `m.id = …` for a grouping, and
    `mix_path IN (SELECT mix_path FROM tracklists_data WHERE track_id = '3c6d86e6')`
    for the mixes of a track.
- After a mix is edited, the page goes back to the tab of the mixes that is
  named "Mixes" (in any case), or the first tab of the mixes, with the query of
  the tab and the mix added to it.

The default query of each type is a setting (see
[turnip settings](#turnip-settings)), which is what a new tab has, and what an
expression (or the value of an arrow) is the condition of.

The app opens the database for each page, so it shows what has been synced since
it was started.

#### Editing

The app changes something by running the same command as from a shell (see
[Setting fields](#setting-fields)), so there is nothing that the app can do
that the command can't.

What something is has the same color on every page (in the lists, the tabs, the
edit page and the tracklists): an artist is rose, a label is green, a version is
blue, a genre is olive, a grouping is sand and a comment is orange. An `ID` (as
the artist, the title or the version) is gray and in italics. Titles
are the color of the text, but the tabs of mixes are teal and the tabs of tracks
are indigo. In the lists, the dates and the numbers are gray. A
name that is a link keeps its color, and is underlined when the mouse is over it.
Purple is only the links in text, the addresses and the buttons.

The ✏️ at the start of a row of any type opens a page with its fields. A field that is checked and has a
value that is different from what it is now has a yellow border. The page is
made from the `fields` table (see [Database](#database)): the fields are in the
order of their `order_number` (after the cover, the artist, the album artist, the title, the
album, the grouping, the track and the disc of a mix, which are first), and the
`type` of a field is what it is in the form (`textbox` is several lines, `heart`
is true or false, `date` says how a date is written). They are all in one form,
and the description of a field (when the mouse is over its name) says if setting
it changes any files:

- What is a tag of the file (or of the files of its mixes) writes those files. It
  has a ♪ after its name.
- The addresses of a mix are written to its cue sheet, and the labels and the
  addresses of a track to the cue sheet of each mix that has it.
- The others only exist in the database. One that the file of a mix also has is
  called what it is of the mix, such as "Mix title" beside "Title".

The fields are on the left and the tracklist of a mix is beside them (or under
them in a narrow window), with all of each shown. Under them is "Save", with how
many changes there are and where the file goes.

Each field that can be set has a checkbox and a value to change it to. Once that is
different, an icon beside it shows what it was when the mouse is over it. Only the fields that are checked are
set. Changing a value checks its field, which stays checked (even if the value is
changed back) until it's unchecked, and that puts back the value it has now. The cover is shown at the top, and checking it shows what to set it to, with
the new cover beside the current one. The track number and its total (and those of the disc) are on one line, as
`3 / 12`. The addresses (and the labels of a track) are a box with one on
each line. What can't be set is under "Details", and the ⓘ of the tracklist says how
it's written. "Show command" at the top of the page shows the command that saving runs, which changes as the
fields are checked and edited:

```text
turnip mixes "mix_id = '1f7a601a'" -set-loved=true -set-title='Group Therapy 698 !'
turnip groupings "grouping_name = 'ASOT'" -set-name='A State of Trance'
```

When the page changes the files (of a mix, or of the mixes of a grouping, an
artist or a genre), it has "Move the file to where it goes in the root
directory after saving", which adds `--organize` to the command (see
[Setting fields](#setting-fields)). It's checked at first. Until the root
directory is set it can't be checked, and the page links to the settings to set
it. The page of a mix also shows where its file is now and where it
would be moved to, one under the other in a fixed width font so that they are
easy to compare. When the new path isn't where the file is, the box has a
yellow border (as a field that changes does), and each character of the new
path that isn't the one at the same place in the path now is yellow. It changes
as the fields are checked and edited (from the fields that are checked).

At the bottom on the right is a red "Remove 1 mix…" button (or the row of any
other type, or "Remove 4 mixes…" for all of the rows of a bulk edit), which runs
the command with `-remove` in place of the fields (see [Removing](#removing)),
after asking to be sure.

"Save" runs that command and goes back to where the row was, and what the
command said is shown if it fails. While it runs, the page shows how many mixes
have been written with a bar, such as "Updating 3 of 15, 0:00:12 left", as a bulk
edit can take a while. "Cancel" goes back without changing anything.

"Bulk edit…" at the top of a view opens the same page for all of the rows of the
query that was run. Only the condition of the `WHERE` of the query is kept, as
that is what finds the rows, so the command has it rather than the key of one:

```text
turnip mixes "mix_artist LIKE '%Above%'" -set-album-artist='Above & Beyond'
```

A query with no `WHERE` is `true`, and then the page warns in red that it
will update all of that type.

Under a field that they don't all have the same value of is how many different
values there are (such as "7 different"), and what they don't all have of what can't be set isn't
listed. A value to change to starts as the one that they all have, or empty. The
rows are changed one at a time and it stops at the first that
fails (see [Setting fields](#setting-fields)).

#### Fields from 1001Tracklists

Fields of a mix can be set from its tracklist on
[1001Tracklists](https://www.1001tracklists.com), the same as
[MixNerd](https://github.com/elliotchance/MixNerd) does. Which fields, and what
they are set to, are the [settings](#turnip-settings). The site only answers a
browser, so the page of the tracklist is sent to the app by a bookmark in your
browser. The edit page of a mix has a button for it to the right of its title, and the ⓘ
to the left of it has the steps:

1. Drag "Send to turnip" to the bookmarks bar. This is only needed once (and
   again if the app is started at another address, or turnip has a new version
   of it).
2. "Search in 1001tracklists" searches the site for the artist and title of
   the mix, in the same tab. Open the tracklist of the mix there. A mix that has
   the address of its tracklist on the site (or its short link, such as
   `https://1001.tl/1u7zqrvk`) in its `urls` has "Open in
   1001tracklists" in place of the search, which goes straight to it.
3. On the tracklist, click the bookmark. It sends the whole page (as the
   browser has it) to the app. The page is for the mix that has its address in
   its `urls` (whatever was searched for), or else for the mix that was searched
   for, which is used once: a page that is sent without a search before it, for
   a tracklist that no mix has, isn't for any mix. The app reads
   the fields from it, and shows the edit page of the mix again with the fields
   of the settings checked and filled in.

Searching leaves the edit page, so anything changed there that wasn't saved is
lost (the button says so). Make any other changes after coming back from the
tracklist. Nothing is changed until it's saved: then the page is kept as the
`mix_page_cache` of the mix (the same as [`turnip import`](#turnip-import)
does), and the tags of the audio file are written and it's synced, the same as
`turnip mixes -set-…` (see [Setting fields](#setting-fields)). A page that is
sent and not saved isn't kept.

The app has a "Settings" page, at the right of the tabs, which changes them by
running `turnip settings`. A field can also start checked with a value in the
address of any edit page, as `set-<field>=<value>`.

### turnip view

```sh
turnip view [--db path] <id>
```

Lists what a view of the app (a tab) has, by running its query. The ID is the
one that `turnip views` lists, which is also in the address of the view in the
app (`/views/<id>`):

```sh
turnip view 5c014ae3
```

What is listed is the same as the command of the type of the view with the
query of the view, so a view of mixes is `turnip mixes "<its query>"`.

### turnip views

```sh
turnip views [--db path]
turnip views [--db path] --add <type> [-set-FIELD=value...]
turnip views [--db path] <id> -set-FIELD=value...
turnip views [--db path] --remove <id>
turnip views [--db path] --duplicate <id> [-set-FIELD=value...]
```

Lists the views of the app in the order of their tabs, with their IDs and how
many rows each had when its query was last run (by the app, by
[`turnip view`](#turnip-view), or when it was added or its query was set):

```text
ID        TYPE        NAME        ROWS  MAIN
581e5824  genres      Genres      7
5e687631  groupings   Groupings   3
5bd593ee  artists     Artists     983
5d5869e1  labels      Labels      34
5c014ae3  mixes       Mixes       135   ✓
522963e7  tracks      Tracks      1401
```

`--add` adds a view of a type (`genres`, `groupings`, `artists`, `labels`,
`mixes` or `tracks`) as the last tab, and lists it with its new
ID. An ID with `-set-FIELD=value` changes that view, and `--remove` removes it.
`--duplicate` adds a copy of a view (its type and its query) as the tab after
it, which isn't the main one. It's named as the view with a number (such as
`Mixes 2`, see the names of `--add`), or else what `-set-name` sets, and
`-set-query` can change its query:

```sh
turnip views --add mixes -set-name='To hear' -set-query='NOT mix_listened'
turnip views 5f088ee1 -set-name='Loved' -set-query='mix_loved' -set-main=true
turnip views --remove 5f088ee1
turnip views --duplicate 5c014ae3 -set-name='Mixes to hear'
```

What can be set, when a view is added or changed:

| Field   | Value                                                                  |
| ------- | ---------------------------------------------------------------------- |
| `name`  | The name of the tab. A new view without one has the name of its type, with a number if there is one already. |
| `query` | The query, which is kept as a whole `SELECT`: a `SELECT` (or `WITH`) as it is, or an expression (such as `mix_loved`) that is the condition of the default query of the type (see `-set-default-query-TYPE` of [turnip settings](#turnip-settings)). Empty is the default query. It has to be one that runs. |
| `main`  | `true` makes it the view that the app opens with, in place of the one that was. |

Nothing is changed if any of it is wrong. The view that is removed can't be the
only one, and the first of the others becomes the main one if it was. The app
changes its tabs by running these commands.

### turnip settings

```sh
turnip settings [--db path] [--dry-run] [-set-NAME=value...]
```

Lists every setting, each as the argument that sets it to what it is, so that a
line can be copied to change it. The settings only exist in the database, and a
new database has the defaults.

The first two are where the files of the mixes are moved to by
[turnip organize](#turnip-organize):

- `-set-root-dir` is the directory that they are moved into. It's empty at
  first, and nothing is moved until it's set. It's a whole path, or starts with
  `~` (which is the home directory).
- `-set-file-name` is where each goes in it, which can have directories.

```text
-set-root-dir=''
-set-file-name='${mix_grouping}/${mix_year}/${mix_artist} - ${mix_title}'
```

Two more are of what else a move does:

- `-set-move-globs` (empty at first, so nothing else is moved) is the other
  files in the folder of a mix that are moved with it into the folder that it
  goes to, as globs one per line, such as `*.jpg`. `*` is every other file in
  the folder. A file of another mix, a cue sheet (which is only moved with its
  own mix, and written again for where it goes), a folder, and a file
  where a file of the same name already is are never moved. A folder that has
  other mixes that stay in it is shared, so a mix only takes the files that are
  named as its file is (such as `Colorcast 291.jpg` of `Colorcast 291.mp3`).
  The rest (such as a `cover.jpg` of the folder) go with the last mix that
  leaves it.
- `-set-remove-empty-dirs` (`false` at first) removes the folder that a move
  leaves empty, and then each folder that it's in that that leaves empty, up to
  (and not) the root directory. A folder that only has a `.DS_Store` is empty.
  A folder that isn't in the root directory is never removed.

```sh
turnip settings -set-move-globs=$'*.jpg\n*.png' -set-remove-empty-dirs=true
```

`-set-cover-file` (`false` at first) writes the cover art of the mixes to
`cover.jpg` in their folders: each folder that has a mix with cover art gets the
cover art of its first mix (in the order of their paths), as it is in the file
when that's a JPEG, and otherwise made a JPEG. A `cover.jpg` that is there
already is replaced when it's not that cover art (such as one that a move glob
moved there with another mix), and left as it is when it is. They are written
after each sync, and after mixes are changed or moved.

Two are of labels, each one per line:

- `-set-ignore-labels` (empty at first) is the names of the labels that are
  never a label of a track (whatever their case), from a cue sheet, a tracklist
  or `-set-labels`, even when the label exists already.
- `-set-comment-labels` (`#\d+` at first) is regular expressions of what in the
  square brackets of a track is its comment rather than a label, whatever its
  case. The whole of a label has to match, so `#\d+` is `[#12]` but not `[Armada #12]`. A cue sheet
  that has one is written with it as the comment when it's read. A `|` is
  only between groups or single characters (`(Premiere)|(Exclusive)`, not
  `Premiere|Exclusive`), so a pattern of its own line is simpler.

```sh
turnip settings -set-ignore-labels=$'Free Download\nWhite Label'
```

Setting either of them also changes what the database has already to what
they say, as a sync only reads the labels of a cue sheet that has changed:

- A label of a track of a tracklist that is a comment is moved to the comment
  of the track in that tracklist, after the comment it has (with `, ` between
  them), such as `[ARMADA / SERVICE FOR DREAMERS]` to the label `ARMADA` and
  the comment `SERVICE FOR DREAMERS`.
- A track doesn't have a label that is ignored or a comment.
- A label that no track has after it is removed, unless it has notes,
  addresses or love, which would be lost. Those are listed, and
  `turnip labels -remove` removes them.
- The cue sheets of the mixes of those tracks are written with them, and read
  back. One that can't be written (such as one of several files) is listed,
  and the rest are written.

With `--dry-run` nothing is set or changed, and it lists the labels that
would be removed (with how many tracks have each) and how many cue sheets
would be written:

```sh
turnip settings --dry-run -set-comment-labels=$'#\\d+\nSERVICE FOR DREAMERS\nFlashback'
```

For each type there is the default query of its tabs in the app (see
[turnip app](#turnip-app)), which is a whole `SELECT` that has to run:

- `-set-default-query-TYPE` (such as `-set-default-query-mixes`) is what a new
  tab of the type has, and what an expression is the condition of: one typed as
  the query of a tab, one of `turnip views -set-query`, and the value of an
  arrow (↗), which opens a new tab. `WHERE ` becomes `WHERE <expression> AND `,
  or the query gets a `WHERE` of its own when it has none, and `WHERE true` is
  replaced by it. At first it's the usual fields of the type in its usual order,
  with `WHERE true` (to be changed, or replaced by a filter) and `LIMIT 100`. The commands (such as
  `turnip mixes`) have their own usual fields, which aren't changed by it.

```sh
turnip settings -set-default-query-genres='SELECT genre_name, genre_mix_count FROM genres WHERE genre_mix_count > 0 ORDER BY genre_mix_count DESC'
```

One is how the genres of a mix are written to its file when they are set
(see [Setting fields](#setting-fields)). The database always has all of them:

- `-set-genre-tags=multiple` (at first) writes each genre as a value of its
  own, in an ID3v2.4 tag and an MP4. An ID3v2.3 tag can only have one value, so
  it has them between commas.
- `-set-genre-tags=comma` writes them as one value with `, ` between them, and
  `-set-genre-tags=slash` with ` / ` between them.
- `-set-genre-tags=first` only writes the first genre.
- `-set-genre-tags=none` doesn't write the genres at all.

Whatever it is, `turnip sync` splits a genre of a file at `, ` and ` / `, so
`Trance / Techno, House` is three genres. A `/` without spaces (as in
`Mixes/A State of Trance`) is part of the genre.

With `first` and `none`, the database has genres that the files don't, so
`turnip sync` keeps the genres of a mix rather than what its file has. Only a
file that has a genre that something else wrote (one that isn't the first of
them, with `first`) has its genres from the file again. With `none`, the
genres are only from a file when it's first added.

```sh
turnip settings -set-genre-tags=first
```

`-set-1001tracklists-source-aliases` (empty at first) is the sources of
1001Tracklists that are another name, one per line as `<source> = <name>`, where
the source is a regular expression that the whole of a source has to match,
whatever its case. A tracklist whose source matches one has the name as its
`${import_grouping}` (the first that matches, in their order), and in its
`${import_name}` in place of the source (such as `Vision Radio S06E38` of
`Noisia's Vision Radio S06E38`). This is for a show that the site names for its
artist, but that has a folder of its own name:

```sh
turnip settings -set-1001tracklists-source-aliases=$'(Noisia\'s )?Vision Radio = Vision Radio\n.*\'s Phoenix Radio = Phoenix Radio'
```

For each field of a mix that the edit page sets, there are two, which are what
is set from its tracklist on 1001Tracklists (see
[Fields from 1001Tracklists](#fields-from-1001tracklists)):

- `-set-1001tracklists-FIELD` is what the field is set to.
- `-set-1001tracklists-FIELD-enabled` is if the field is set at all (`true` or
  `false`). A field that isn't enabled keeps what it would be set to, for when
  it is enabled again.

The defaults are mostly the settings of MixNerd, but the title is only the
title (without the date), and the episode, the location and the tracklist are
set too. They
are the only ones that are enabled:

```text
-set-root-dir=''
-set-file-name='${mix_grouping}/${mix_year}/${mix_artist} - ${mix_title}'
-set-move-globs=''
-set-remove-empty-dirs=false
-set-cover-file=false
-set-ignore-labels=''
-set-comment-labels='#\d+'
-set-genre-tags=multiple
-set-1001tracklists-source-aliases=''
-set-default-query-genres='SELECT genre_loved, genre_name, genre_mix_count, genre_size
FROM genres
WHERE true
ORDER BY genre_name
LIMIT 100'
...
-set-1001tracklists-grouping='${import_grouping}'
-set-1001tracklists-grouping-enabled=true
-set-1001tracklists-track-number=''
-set-1001tracklists-track-number-enabled=false
-set-1001tracklists-track-total=''
-set-1001tracklists-track-total-enabled=false
-set-1001tracklists-disc-number=''
-set-1001tracklists-disc-number-enabled=false
-set-1001tracklists-disc-total=''
-set-1001tracklists-disc-total-enabled=false
-set-1001tracklists-artist='${import_artist}'
-set-1001tracklists-artist-enabled=true
-set-1001tracklists-album-artist='${import_artist}'
-set-1001tracklists-album-artist-enabled=true
-set-1001tracklists-title='${import_name}'
-set-1001tracklists-title-enabled=true
-set-1001tracklists-album='${import_date} ${import_name}'
-set-1001tracklists-album-enabled=true
-set-1001tracklists-date='${import_year}'
-set-1001tracklists-date-enabled=true
-set-1001tracklists-genre='${import_genre}'
-set-1001tracklists-genre-enabled=true
-set-1001tracklists-comment='${import_short_link}'
-set-1001tracklists-comment-enabled=true
-set-1001tracklists-composer=''
-set-1001tracklists-composer-enabled=false
-set-1001tracklists-cover='${import_artwork}'
-set-1001tracklists-cover-enabled=true
-set-1001tracklists-loved=''
-set-1001tracklists-loved-enabled=false
-set-1001tracklists-name='${import_name}'
-set-1001tracklists-name-enabled=true
-set-1001tracklists-episode='${import_episode}'
-set-1001tracklists-episode-enabled=true
-set-1001tracklists-location='${import_location}'
-set-1001tracklists-location-enabled=true
-set-1001tracklists-tracklist='${import_tracklist}'
-set-1001tracklists-tracklist-enabled=true
-set-1001tracklists-urls=''
-set-1001tracklists-urls-enabled=false
```

A field that is enabled is set to its value, where each variable is replaced by
what the tracklist has (and each expression by what it is, see below), and the
spaces at the start and the end are removed. A field whose value is only
variables and expressions that are nothing for the tracklist (such as a
tracklist without a genre) isn't set either. The variables:

Each variable starts with `import_`, as it's what is imported, so that it isn't
taken for a field of a mix (such as `${mix_artist}` in a file name). The rest of
it is the field that it's usually for (such as `${import_grouping}` for the
grouping), or what the page has (such as `${import_url}`).

| Variable                | Value                                                              |
| ----------------------- | ------------------------------------------------------------------ |
| `${import_artist}`      | The artist, from the title of the tracklist, such as `Sound Quelle`. |
| `${import_name}`        | The name of the mix: the title of the tracklist without the artist, the location and the date, such as `Colorcast 291`. It usually has the source, the episode and a subtitle. It's what is before the date if the title isn't `<artist> - <name> <date>` (or with `@`), and the whole title without a date. A source with an alias has the alias in its place (see `-set-1001tracklists-source-aliases`). |
| `${import_episode}`     | The episode, which is the number at the end of the name, such as `291` (or `1000` of `Episode 1000`, `Ep. 1000` or `#1000`). A number that looks like a year (such as `Ibiza 2026`) isn't one, unless it's said to be an episode. What is before the first comma is first, as what is after it is a subtitle, such as `259` of `Colorcast 259, Colorize`. |
| `${import_location}`    | Where a set at an event was played, which is what is after the `@` of `<artist> - <name> @ <location> <date>` (such as `Area One, Ahoy, Rotterdam, Netherlands` of `Armin van Buuren - A State Of Trance Festival @ Area One, Ahoy, Rotterdam, Netherlands 2025-02-21`), or what is after the first comma (not in brackets) of `<artist> @ <name>, <location> <date>`, such as `Ziggo Dome Amsterdam, Netherlands` of `Above & Beyond @ ABGT 200, Ziggo Dome Amsterdam, Netherlands 2016-09-24`. When what is first after the `@` is a stage (it ends with Stage, Area, Room, Tent or Floor, or starts with Area, Room or Stage, such as `Main Stage` or `Area One`), it's `<artist> @ <stage>, <name>, <location> <date>` and the stage is the start of the location, such as `Who's Afraid Of 138?! Stage, Brabanthallen Den Bosch, Netherlands` (and the name is `A State Of Trance 600 The Expedition`) of `Arctic Moon @ Who's Afraid Of 138?! Stage, A State Of Trance 600 The Expedition, Brabanthallen Den Bosch, Netherlands 2013-04-06`. If the title ends with brackets that have a comma in them, it's what is in them without a date, such as `Tang Club, Beijing, China` of `Armin van Buuren @ A State Of Trance 320 (Tang Club, Beijing, China 2007-09-30) 2007-10-04`. It's empty for any other title. |
| `${import_date}`        | The date, from the title, such as `2026-10-15`. |
| `${import_year}`        | The year of the date, such as `2026`. |
| `${import_grouping}`    | The source that the name has, which is the radio show or the event, such as `Colorcast` (rather than a stage or a venue that the title also links to, such as `A State Of Trance` of `Arctic Moon @ Who's Afraid Of 138?! Stage, A State Of Trance 600 The Expedition, Brabanthallen Den Bosch, Netherlands`), or else the first source, or the name of its alias (see `-set-1001tracklists-source-aliases`). |
| `${import_genre}`       | The styles of music, one per line, such as `Trance` and `Progressive` of `Trance, Progressive`. |
| `${import_track_count}` | How many tracks it has. |
| `${import_tracklist}`   | The tracks as a [tracklist](#tracklist), such as `[1:02:03] 7. Artist - Title (Version) [Label]` (a track without a time on the site has the known time of the same track in the tracklist the mix has now, or else an estimate. The tracks of both are lined up in their order, passing over any that only one has (such as an intro), and the artists and titles only have to be alike (most of their words), as `feat.`, `ft.` and spellings differ such as `[~1:02:03]`). |
| `${import_title}`       | The whole title of the tracklist as it is, such as `Sound Quelle - Colorcast 291 2026-10-15`. |
| `${import_url}`         | The address of the page of the tracklist. |
| `${import_short_link}`  | The short link of the tracklist, such as `https://1001.tl/1u7zqrvk`. |
| `${import_artwork}`     | The address of the image of the artwork. |
| `${import_duration}`    | How long it is, such as `1:59:47`. |

### Expressions

`${{ ... }}` is an expression of SQL, which is replaced by what it is. It can use
everything that a query of the app can (such as `CASE`, `COALESCE`, `NULLIF`,
`||`, `UPPER`, `SUBSTRING` and `CAST`), and each variable is a column of the
same name (without the `${}`). NULL is nothing. The values of the columns are
never a part of the SQL, so a quote in a title is only a quote.

A part that is only there with a value, such as the location of a set at an
event:

```
${import_name}${{ COALESCE(' @ ' || NULLIF(import_location, ''), '') }}
```

That is `Colorcast 291` of `Sound Quelle - Colorcast 291 2026-10-15`, and
`A State Of Trance Festival @ Ahoy, Rotterdam, Netherlands` of
`Armin van Buuren - A State Of Trance Festival @ Ahoy, Rotterdam, Netherlands 2025-02-21`.
The same as a `CASE`:

```
${{ CASE WHEN import_location = '' THEN import_name ELSE import_name || ' @ ' || import_location END }}
```

An expression also has the fields of the mix as columns (see
[turnip mixes](#turnip-mixes)), such as `file_comment` or `mix_title`, as they
are before anything is set. Only `mix_new_path` isn't one. So a field can be set
from what it was, such as a comment that starts with the short link of the
tracklist and keeps the notes that are after it (with an empty line between
them), where a link that is already there is replaced:

```
${import_short_url}${{ U&'\000A\000A' || TRANSLATE_REGEX('^https://1001\.tl/\S+\s*' IN file_comment WITH '') }}
```

Or a grouping that is only set when the mix doesn't have one:

```
${{ COALESCE(NULLIF(file_grouping, ''), import_source) }}
```

The expressions run in the database, so they can also use its own functions,
made with `CREATE FUNCTION` (vsql), such as one that pads an episode to three
digits:

```sql
CREATE FUNCTION episode_number(e VARCHAR(100)) RETURNS VARCHAR(100) CONTAINS SQL
  RETURN CASE WHEN e SIMILAR TO '[0-9]+' AND CHAR_LENGTH(e) < 3 THEN LPAD(e, 3, '0') ELSE e END
```

```
${{ episode_number(import_episode) }}
```

An expression that can't be run (such as one with a column that isn't a
variable or a field) is an error when the setting is saved, and an expression that fails
for a tracklist (such as a `CAST` of what isn't a number) is an error when it's
imported.

A setting is changed with the argument that it is listed as (in single quotes,
so that the shell leaves the variables), and then they are all listed:

```sh
turnip settings -set-1001tracklists-comment='${import_short_link}
${import_tracklist}'
turnip settings -set-1001tracklists-album-enabled=false
turnip settings -set-1001tracklists-composer='${import_grouping}' -set-1001tracklists-composer-enabled=true
```

A variable has to be one of the above, and an enabled setting has to be `true`
or `false`. Nothing is changed if any of it is wrong. The settings page of the
app changes them by running this command.

The settings page also has a preview (which is hidden until it's opened) of
where `turnip organize` would put some example mixes, which changes as the root
directory and the file name are typed (before they are saved). The examples
aren't of the library: they show a mix with all of its fields, one without a
grouping, one without a date, one with a slash and a colon, and one
that only has its file.

### turnip import

```sh
turnip import [--db path] [--set] <mix> [page]
```

Keeps the page of the tracklist of a mix (by its ID) on 1001Tracklists, and
shows the fields that the [settings](#turnip-settings) of 1001Tracklists set
from it, as the arguments that set them (see [Setting fields](#setting-fields)).
The page is the whole HTML of the page as the browser has it, which is what the
bookmark of the [app](#turnip-app) sends, from a file, or `-` for what is read
from the input. It's kept as the `mix_page_cache` of the mix (with when, as
`mix_page_cache_time`), in place of the one that it had. It's kept compressed
with gzip (the `page_gzip` column of `mixes_data`, see vsql's `COMPRESS`), which
is many times smaller, and `mix_page_cache` is the text of it again. A page that isn't of a
tracklist on 1001Tracklists isn't kept.

The whole page is kept so that it can be read again: without a page, the page
that the mix has kept is read again, such as when turnip reads more from a page
or reads one better. With `--set` the fields are set as well, the same as
`turnip mixes <mix> -set-…`, which writes the file of the mix.

```sh
turnip import 10cd09e5 ~/Downloads/tracklist.html
```

```text
-set-grouping='Monstercat Podcast'
-set-artist=MONSTERCAT
-set-title='2014-10-30 Monstercat Podcast #32'
-set-date=2014-10-30
-set-genre='Progressive House
Mainstage
Dubstep'
...
```

```sh
turnip import --set 10cd09e5
```

### turnip likes

```sh
turnip likes [--db path] [--dry-run] [mix...]
```

Loves the tracks that are liked (their heart is on) on the kept pages of the
tracklists of mixes (see [`turnip import`](#turnip-import)): of the mixes with
the IDs, or else of every mix that has a kept page. A page only has the likes
when it was saved while signed in to 1001Tracklists.

A liked track of a page is the track of the tracklist of the mix at its place
(lined up as an imported tracklist is), when their artists and titles are
alike. One that isn't there, or that is an `ID` there, isn't loved and is
listed with a `?`. A track that isn't liked isn't changed, so nothing is
unloved. `--dry-run` only shows what would be loved:

```text
1c9dfe92 2019-07-18 A State of Trance #923
  Tinlicker ft. Run Rivers - Lost
1e761b99 2011-03-17 A State Of Trance 500 @ Trinity Club, Cape Town, South Africa
  ? ARTY & Mat Zo - Rebound is not a known track of the tracklist of the mix
1 tracks were loved, of 3 liked in 2 of 195 kept tracklist pages (the others were loved already)
1 liked tracks (with ?) are not known tracks of the tracklists of their mixes (or are IDs there), so they were not loved
```

### turnip organize

```sh
turnip organize [--db path] [--dry-run] [query]
```

Moves the files of the mixes into the root directory, each to the path that the
file name (see [turnip settings](#turnip-settings)) makes from its fields, and
changes where they are in the database. The query is as for
[turnip mixes](#turnip-mixes): only the mixes that it lists are moved, or all of
them without one. The root directory has to be set first:

```sh
turnip settings -set-root-dir=/Volumes/Music/Mixes
turnip organize --dry-run "mix_grouping = 'Colorcast'"
```

```text
2 of 4 mixes to move into /Volumes/Music/Mixes
skipped ~/Downloads/mixes/cc-copy.mp3: /Volumes/Music/Mixes/Colorcast/2026/Sound Quelle - Colorcast 291.mp3 is where another mix goes
[1/2] ~/Downloads/mixes/cc291.mp3 (with its cue sheet)
    -> /Volumes/Music/Mixes/Colorcast/2026/Sound Quelle - Colorcast 291.mp3
[2/2] ~/Downloads/mixes/cc292.mp3
    -> /Volumes/Music/Mixes/Colorcast/2026/Sound Quelle - Colorcast 292.mp3

nothing moved (--dry-run), 1 already there, 1 skipped
```

Organize also makes what goes with each mix right for where it is, including
the mixes that are already there (but not in a dry run): each cue sheet is
written again as turnip writes it (one that would be the same isn't touched),
and with `-set-cover-file=true` each folder's `cover.jpg` is made the cover art
of its first mix.

Where every mix goes is worked out first, so the number of moves is known, and
each move is then shown, numbered, as it's done. `--dry-run` (or `-dry-run`, and
it can be after the query) only shows them. A mix is skipped (and not moved)
when a file is already where it would go, or another mix goes there. Every move
(also from the app, `-organize` of a sync or of a set) checks again right
before the file is moved, and fails rather than replace a file that is there.

With `-set-move-globs` (see [turnip settings](#turnip-settings)), each other
file that is moved with a mix is under it as `+` and its name, and each that
isn't (as a file is already where it would go) as `!` and why:

```text
[1/1] /Volumes/Music/Mixes/in/cc291.mp3
    -> /Volumes/Music/Mixes/Colorcast/2026/Sound Quelle - Colorcast 291.mp3
    +  cover.jpg
    !  notes.txt is not moved, /Volumes/Music/Mixes/Colorcast/2026/notes.txt already exists
```

With `-set-remove-empty-dirs=true`, each folder that the moves leave empty is
removed (up to the root directory) and printed as
`removed the empty directory …`.

`mix_new_path` of a mix is where it would be moved to, which is the same as its
`mix_path` when it's already there, and empty when the root directory isn't
set. It's calculated whenever the mixes change, and for all of them when the
root directory or the file name is changed, so the mixes that would be moved
are:

```sh
turnip mixes "mix_new_path <> mix_path"
```

In the app, "Organize…" (such as "Organize 4 mixes…") at the top of a view of mixes shows where the mixes that
its query lists would be moved to, and moves them (by running
`turnip organize` with the query) when "Organize" is pressed.

The file name is text with the fields of the mix as variables, where a `/` is a
directory. A variable is any field of the view of the mixes (see
[turnip mixes](#turnip-mixes)), by its name, such as `${mix_artist}`,
`${mix_title}`, `${mix_name}`, `${mix_grouping}`, `${mix_episode}`,
`${mix_date}`, `${mix_year}` (the year of the date), `${mix_track_number}`,
`${mix_format}` or `${mix_id}`. Only `${mix_new_path}` can't be, as it's where
the file name puts the mix. The extension of the file is added to it.

It can also have expressions, `${{ ... }}`, which are SQL with the fields of the
mix as columns (such as `mix_track_number`), as the expressions of
[1001Tracklists](#expressions) are. They run in the database, so they can use
its functions too. A `/` in one isn't a directory. An expression that can't be
run is an error when the setting is saved. For example, a mix in more than one
file (such as a radio show in two parts) can have its track number, with 2
digits, after the date:

```
${mix_date}${{ CASE WHEN mix_track_total > 1 THEN ' ' || LPAD(CAST(mix_track_number AS VARCHAR(10)), 2, '0') ELSE '' END }} ${mix_artist} - ${mix_name}
```

which is `2001-11-01 01 Armin van Buuren - A State of Trance #20` for the first
of two parts, and `2026-10-15 Sound Quelle - Colorcast 291` for a mix in one
file.

- What can't be in the name of a file on some disks (`/ \ : * ? " < > |`) is a
  dash, and spaces in a row are one.
- Spaces, dashes and dots at the start and the end of a directory or a name are
  removed, so a mix without a title is `Artist` rather than `Artist - `.
- A directory that is empty for a mix (such as the grouping of a mix without
  one) is left out. A mix whose name is empty keeps the name of its file.
- A directory that already exists in another case (on a Mac, where `ASOT` and
  `asot` are the same) is used as it is.

A mix with a cue sheet has it moved next to it, with the same name and `.cue`,
and it's written again as turnip writes it (see [tracklist](#tracklist)), with
the new name of the audio file. A mix
whose cue sheet is of several audio files is skipped. A file can be moved to
another disk. When a directory in the root directory is left empty by a move,
it is removed (and so is each directory that it was in that that leaves empty).

What the database has of the mix stays with it: its ID, its listens, its
tracklist and if it's loved.

### turnip search

```sh
turnip search [--db path] <words>
```

Finds the first 10 mixes that have every word somewhere in their artist or
title, with the newest first. A word can be any part of one, the words can be in
any order, and case and accents don't matter, so this finds Tiësto at A State Of
Trance 650:

```sh
turnip search tiesto trance 65
```

The app has the same search at the top of every page (see
[turnip app](#turnip-app)).

### turnip stats

```sh
turnip stats [--db path]
```

Shows the totals of everything in the database:

```text
Mixes:      47
Duration:   63:41:12 (2.7 days)
Size:       7.9 GB
Artists:    14
Groupings:  1
Genres:     4
Listened:   4 of 47 mixes (6 listens)
```

## Database

A `.turnip` file is a vsql database. Each type that is listed (see
[Queries](#queries)) is a view with the same name, and its columns are the
fields that `turnip fields` describes, which start with what they are of (such
as `mix_title`). A query is of the views. The tables keep the names of their
columns without it (such as `title` of `mixes_data`).

Each view is on top of a table that has what is stored of the type, which has
`_data` at the end of its name, such as `mixes_data` for `mixes`. The rest of
the view is calculated from the other tables whenever it's queried, such as how
many mixes an artist has or how many tracks a mix has, so it's always
right. Those columns are marked "calculated" below, and they aren't in the
table. What is changed (by turnip, or by SQL) is changed in the tables.

The columns below are named as they are in the tables. In the views each one
starts with what it is of (`title` of `mixes_data` is `mix_title` of `mixes`,
and `track_count` of the `artists` view is `artist_track_count`), which is
what `turnip fields` lists.

A name (such as an artist) is matched without its case, so the tables that have
names have columns of them in lower case for the views to find them by, which end
with `_key` (such as `artist_key`). They are generated by vsql from the names,
and they have indexes.

Each table of a type has `added_time` and `modified_time` (TIMESTAMP WITH TIME
ZONE, in UTC), which the views have as the local date and time (as VARCHAR).

The text of the tracklist of a mix is the one column that is calculated but is
kept in the table, as SQL can't write it. It's written at the end of every
`turnip sync`.

The `mixes` view has one row for each audio file:

| Column          | Type             | Description                                 |
| --------------- | ---------------- | ------------------------------------------- |
| `path`          | VARCHAR          | The absolute path (this is the primary key) |
| `id`            | VARCHAR          | A short random ID that never changes        |
| `title`         | VARCHAR          | Tag                                         |
| `artist`        | VARCHAR          | Tag                                         |
| `album`         | VARCHAR          | Tag                                         |
| `album_artist`  | VARCHAR          | Tag                                         |
| `composer`      | VARCHAR          | Tag                                         |
| `genre`         | VARCHAR          | Tag: its genres with `, ` between them (see `mix_genres`) |
| `"GROUPING"`    | VARCHAR          | The grouping tag, which is `grouping` in a query of turnip |
| `date`  | VARCHAR          | Date tag, as written (often only the year)  |
| `track_number`  | INTEGER          | The number of the track tag (the `3` of `3/12`) |
| `track_total`   | INTEGER          | The total of the track tag (the `12` of `3/12`) |
| `disc_number`   | INTEGER          | The number of the disc tag                  |
| `disc_total`    | INTEGER          | The total of the disc tag                   |
| `comment`       | VARCHAR          | Tag                                         |
| `format`        | VARCHAR          | The codec, such as `mp3` or `flac`          |
| `duration`      | DOUBLE PRECISION | Seconds                                     |
| `bit_rate`      | INTEGER          | Bits per second                             |
| `sample_rate`   | INTEGER          | Hz                                          |
| `channels`      | INTEGER          |                                             |
| `size`          | BIGINT           | Bytes                                       |
| `audio_modified_time` | BIGINT   | The audio file's modified time (Unix seconds) |
| `cue_path`      | VARCHAR          | The cue sheet that points to the file       |
| `cue_modified_time` | BIGINT       | The cue sheet's modified time (Unix seconds) when it was last loaded, 0 before |
| `track_count`   | INTEGER          | Calculated: how many tracks it has in `tracklists_data`, 0 without a cue sheet |
| `track_duration` | DOUBLE PRECISION | Calculated: how long those tracks play for (the `duration` of each in `tracklists_data`), 0 without a cue sheet |
| `cover_id`      | VARCHAR          | The `id` of its cover in `covers`           |
| `cover_format`  | VARCHAR          | The format of the cover art in the file, such as `jpeg` or `png` |
| `cover_size`    | INTEGER          | The bytes of the cover art in the file      |
| `cover_width`   | INTEGER          | The width of the cover art in the file, in pixels |
| `cover_height`  | INTEGER          | The height of the cover art in the file, in pixels |
| `listened_time`   | VARCHAR          | Calculated: the local date of its last listen |
| `listened_count` | INTEGER         | Calculated: how many rows it has in `listened` |
| `listened_duration` | DOUBLE PRECISION | Calculated: its `duration` for each of those |
| `listened`      | BOOLEAN          | Calculated: if it has any                   |
| `loved`         | BOOLEAN          | If it's loved                               |
| `name`          | VARCHAR          | Its name, which only exists in the database |
| `new_path`      | VARCHAR          | Calculated: where `turnip organize` would move it to (empty without a root directory) |
| `episode`       | VARCHAR          | Its episode, which only exists in the database |
| `location`      | VARCHAR          | Where it was played, which only exists in the database |
| `tracklist`     | VARCHAR          | Calculated (at the end of a sync): the text of its tracklist |

No column of a table is `NULL` (other than the `row_count` of a view). A tag
that the file doesn't have is empty text (or `0` for a number), and a track or
disc number that isn't a number is `0`.

The `mixes`, `tracks`, `artists`, `groupings`, `genres` and `labels` views all have a `loved` column (BOOLEAN), which is if it's loved.
They also all have `url_count` (INTEGER) and `urls` (VARCHAR), which are
calculated from the tables of addresses below: how many addresses it has, and
all of them in the order of the addresses with a new line between them (empty
without any).

The `covers` table has the cover art of the files. The files that have the same
cover art have the same cover, and a cover is never removed:

| Column         | Type    | Description                                      |
| -------------- | ------- | ------------------------------------------------ |
| `id`           | VARCHAR | Primary key. It's from the image (a part of its SHA-256) |
| `content_type` | VARCHAR | Always `image/jpeg`                              |
| `format`       | VARCHAR | Always `jpeg`                                    |
| `size`         | INTEGER | The bytes of the image                           |
| `width`        | INTEGER | The width of the image in pixels                 |
| `height`       | INTEGER | The height of the image in pixels                |
| `data`         | VARCHAR | The image in Base64, no larger than 256x256      |

The format, size, width and height are of the image as it's kept, which has
been made smaller if the cover art of the file was larger. The ones of the cover
art that is in the file are the `cover_` columns of `mixes`.

The `tracks` view has every track that has been in a cue sheet. A track is an
artist, a title and a version (the case is ignored, and the first way they were
written is kept), so the same track in several mixes is one row. Like an artist, a track is
added by `turnip sync` and never removed:

| Column      | Type    | Description                                         |
| ----------- | ------- | --------------------------------------------------- |
| `id`        | VARCHAR | Primary key. A short ID that never changes          |
| `artist`    | VARCHAR | The `PERFORMER` of the cue sheet, empty for `ID`    |
| `title`     | VARCHAR | Without the version and the square brackets, empty for `ID` |
| `version`   | VARCHAR | The parentheses at the end of the title, empty for none |
| `mix_count` | INTEGER | Calculated: how many files (that are in the database) have it in their tracklist |
| `mix_duration` | DOUBLE PRECISION | Calculated: how long those files are together |
| `labels`    | VARCHAR | Calculated: its labels from `track_labels`, in order with ` / ` between them, such as `ARMADA / DRUMCODE` |

The `mix_genres` table has the genres of each mix, as a set: it's what the
`genre` of the mix is split into (at its commas), once whatever its case, and
it's kept that way whenever the genre changes. A mix without a genre has the
genre with an empty name:

| Column      | Type    | Description                                         |
| ----------- | ------- | --------------------------------------------------- |
| `mix_path`  | VARCHAR | The `path` of the mix                               |
| `genre`     | VARCHAR | The genre, as the mix has it                        |
| `genre_key` | VARCHAR | Calculated: the genre in lower case                 |

The `track_labels` table has the labels of each track, as a set: a label is
added when a tracklist that has it is read, once whatever its case, and it's
never removed (unless the track is):

| Column      | Type    | Description                                         |
| ----------- | ------- | --------------------------------------------------- |
| `track_id`  | VARCHAR | The `id` of the track                               |
| `label`     | VARCHAR | The label, as it was first written                  |
| `label_key` | VARCHAR | Generated: the label in lower case                  |

The `tracklists_data` table has the tracks of each file in the order they are
played, which are read from its cue sheet. It's what links the mixes and the
tracks (a tracklist isn't a type, so there is no view of it): `track_count` of
a mix, `mix_count` of a track and `track_count` of a grouping are counted from
it, and a query can use it in a subquery or a join (see [Queries](#queries)):

| Column           | Type             | Description                          |
| ---------------- | ---------------- | ------------------------------------ |
| `mix_path`       | VARCHAR          | The `path` of the file               |
| `track_number`   | INTEGER          | The position in the tracklist, from 1 (whatever the numbers in the cue sheet are). The primary key with `mix_path` |
| `track_id`       | VARCHAR          | The `id` of the track in `tracks`    |
| `start_time`     | DOUBLE PRECISION | Seconds: where the track starts in the file |
| `duration`       | DOUBLE PRECISION | Seconds: up to the start of the next track, or the end of the file for the last one |
| `notes`          | VARCHAR          | The comment of the track in this mix (`REM COMMENT`, or what was in curly brackets in its title) |
| `label`          | VARCHAR          | The label of the track in this mix (`REM LABEL`) |
| `estimated`      | BOOLEAN          | If `start_time` is estimated (see [Tracklist](#tracklist)) |

It also has `added_time` and `modified_time`. A track can be in the tracklist
of a mix more than once, as each row is a position. The rows of a mix are
replaced whenever its cue sheet is read (a row that is the same as it was keeps
its times), and they are removed with the mix.

The `artists` view has every artist that a file (as its artist or its album
artist) or a track (the `PERFORMER` in a cue sheet) has had:

| Column        | Type    | Description                                    |
| ------------- | ------- | ---------------------------------------------- |
| `name`        | VARCHAR | Primary key                                    |
| `mix_count`   | INTEGER | Calculated: how many files have the artist, as their artist or album artist |
| `mix_duration` | DOUBLE PRECISION | Calculated: how long those files are together |
| `track_count` | INTEGER | Calculated: how many rows of `tracks` have the artist |
| `track_duration` | DOUBLE PRECISION | Calculated: how long those tracks play for in the tracklists together (each time) |
| `notes`       | VARCHAR | Only in the database, `turnip sync` keeps them |

An artist is added by `turnip sync` and it's never removed, so an artist stays
(with counts of 0) when no file or track has it any more. The case of a name is
ignored, and the first way that it was written is kept.

The `labels` view has every label that a track has had, which is added and kept
in the same way as an artist:

| Column        | Type    | Description                                    |
| ------------- | ------- | ---------------------------------------------- |
| `name`        | VARCHAR | Primary key                                    |
| `track_count` | INTEGER | Calculated: how many tracks have the label (in `track_labels`) |
| `track_duration` | DOUBLE PRECISION | Calculated: how long those tracks play for in the tracklists together (each time) |
| `notes`       | VARCHAR | Only in the database, `turnip sync` keeps them |

The `genres` view has every genre that a file has had, which is also added and
kept in the same way. The one with an empty `name` is the files that have no
genre:

| Column           | Type    | Description                                     |
| ---------------- | ------- | ----------------------------------------------- |
| `name`           | VARCHAR | Primary key                                     |
| `mix_count`      | INTEGER | Calculated: how many files have the genre (in `mix_genres`) |
| `mix_duration`   | DOUBLE PRECISION | Calculated: how long those files are together |
| `listened_count` | INTEGER | Calculated: how many of those have been listened to |
| `listened_duration` | DOUBLE PRECISION | Calculated: how long those that have been listened to are together |
| `size`           | BIGINT  | Calculated: the bytes of its files              |

The `groupings` view has every grouping that a file has had. The one with an
empty `name` is the files that have no grouping. A grouping is also only added
by `turnip sync`:

| Column           | Type    | Description                                     |
| ---------------- | ------- | ----------------------------------------------- |
| `name`           | VARCHAR | Primary key                                     |
| `earliest_date`  | VARCHAR | Calculated: the first `date` of its files |
| `latest_date`    | VARCHAR | Calculated: the last `date` of its files |
| `mix_count`      | INTEGER | Calculated: how many files have the grouping    |
| `mix_duration`   | DOUBLE PRECISION | Calculated: how long those files are together |
| `listened_count` | INTEGER | Calculated: how many of those have been listened to |
| `listened_duration` | DOUBLE PRECISION | Calculated: how long those that have been listened to are together |
| `track_count`    | INTEGER | Calculated: how many rows of `tracks` are in the tracklists of those files |
| `track_duration` | DOUBLE PRECISION | Calculated: how long the tracks in the tracklists of those files play for together (each time) |
| `size`           | BIGINT  | Calculated: the bytes of its files              |
| `notes`          | VARCHAR | Only in the database, `turnip sync` keeps them  |
| `cover_id`       | VARCHAR | The `id` of its cover art in `covers`           |

The cover art of a grouping is the cover art of the first of its files (in the
order of their paths) that has any, at the first sync where there is one. It's
never changed after that. The files that have no grouping don't have one.

There is a table of addresses (such as the page of an artist, or where a mix is
from) for each of those, with the column that says what the address is of:

| Table           | Column          | What it is                      |
| --------------- | --------------- | ------------------------------- |
| `mix_urls`      | `mix_id`        | The `id` of the mix             |
| `track_urls`    | `track_id`      | The `id` of the track           |
| `artist_urls`   | `artist`        | The `name` of the artist        |
| `grouping_urls` | `"GROUPING"`    | The `name` of the grouping      |
| `genre_urls`    | `genre`         | The `name` of the genre         |
| `label_urls`    | `label`         | The `name` of the label         |

Each also has `url` (VARCHAR, the primary key with the first column) and `notes`
(VARCHAR). They only exist in the database, and they're set with `-set-urls`
(see above) or on the edit page. A row can be inserted into the database too,
and it's in the `url_count` and `urls` of what it's of straight away. A name is matched without its case,
so the tables of the addresses of names also have a generated column of it in
lower case, such as `artist_key`.

The `listened` table has a row for each time that a file was listened to, so a
file can have many:

| Column        | Type      | Description                    |
| ------------- | --------- | ------------------------------ |
| `path`        | VARCHAR   | The `path` of the file         |
| `listened_time` | TIMESTAMP WITH TIME ZONE | When it was listened to (in UTC) |

Listens only exist in the database. They are not read from or written to the
tags of the files, and `turnip sync` does not change them.

The `fields` table is the registry of every field of every type, which is what
`turnip fields`, the help of the commands and the app describe the fields from:

| Column        | Type    | Description                                              |
| ------------- | ------- | -------------------------------------------------------- |
| `table_name`  | VARCHAR | The view that it's a column of, such as `mixes`          |
| `column_name` | VARCHAR | The column, such as `mix_count`. The primary key with `table_name` |
| `cli_name`    | VARCHAR | The argument that sets it, such as `-set-title`, or empty for one that can't be set |
| `type`        | VARCHAR | How it's shown and what it can be, such as `number`, `textbox` or `date` (see [turnip fields](#turnip-fields)). Not the type of the column |
| `updatable`   | BOOLEAN | If it can be set. What is only read (such as `bit_rate`) can't be |
| `id3_tag`     | VARCHAR | The frame of the ID3v2 tag that it's read from and written to, such as `TIT2`, or empty for one that isn't of the audio file |
| `description` | VARCHAR | What the field is, in a sentence                         |
| `group_name`  | VARCHAR | The group that it's in, such as `Audio file` or `Database only` |
| `order_number` | INTEGER | The order of the fields in the app, although the edit page of a mix has some of them first |

`group_name` and `order_number` are only for the app. A command lists the fields
in the order of their names.

It's written by `turnip init` from what turnip knows of its fields, and
`turnip sync` writes it again if it's not that, so a change to it doesn't last.

The `views` table has the tabs of the [app](#turnip-app):

| Column      | Type    | Description                                          |
| ----------- | ------- | ---------------------------------------------------- |
| `id`        | VARCHAR | Primary key. A short random ID, for `/views/<id>`    |
| `kind`      | VARCHAR | The type: `genres`, `groupings`, `artists`, `labels`, `mixes` or `tracks` |
| `name`      | VARCHAR | What its tab is called                               |
| `query`     | VARCHAR | Its query, which is SQL                              |
| `tab_order` | INTEGER | The tabs are in this order                           |
| `is_main`   | BOOLEAN | True for the one view that the app opens with        |
| `row_count` | INTEGER | How many rows its query had when it was last run, which its tab shows. NULL when it never ran |

The views only exist in the database, and `turnip sync` does not change them.

The `settings` table has the [settings](#turnip-settings):

| Column    | Type    | Description                                                    |
| --------- | ------- | -------------------------------------------------------------- |
| `name`    | VARCHAR | Primary key. The name, such as `1001tracklists_album_artist`   |
| `setting` | VARCHAR | Its value, such as `${import_artist}`, or `true` or `false`    |

It only has the settings that were set: one that isn't in it has its default.
The settings only exist in the database too.

The `turnip` table has the version of the database, which is how many
migrations it has had. A migration is a change to the schema, and turnip has a
list of them in their order. `turnip init` makes a new database with all of
them from the first, and a database that was made by an older turnip has the
ones that it hasn't had when it's opened (each one with its version, or not at
all), so it's upgraded with everything in it. A database that was made by a
newer turnip is refused. There are ten migrations so far:

1. Makes the tables.
2. Takes away the tracklists as a type (a tracklist is only what links the
   mixes and the tracks now, see `tracklists_data`): the `tracklists` view is
   dropped, the tabs of the tracklists and the `default_query_tracklists`
   setting are removed (the first tab becomes the main one if a tab that was
   removed was), and `track_tracklist_count` is `track_mix_count` in the
   queries of the tabs and the default queries. The `loved` column of
   `tracklists_data` is dropped, as a track is only loved as a track.
3. Writes the text of every tracklist again, so that the track numbers have
   zeros in front of them (such as `01.` in a mix of 10 or more tracks) to line
   up.
4. Writes the text of every tracklist again, so that a time that was estimated
   is in it, such as `[~0:05:30]`.
5. Writes the text of every tracklist again, so that where any times are
   estimated, the others have a space to line up, such as `[ 0:05:30]`.
6. Gives a label a parent, so a label written as `COLORIZE (ENHANCED)` is
   `COLORIZE` with the parent `ENHANCED`.
7. Renames the fields of the audio file of a mix to start with `file_` (such
   as `mix_title` to `file_title`), in the queries of the tabs, the default
   queries, the file name and the settings of 1001Tracklists.
8. Gives a mix the `mix_*` fields of its own, which start as what the tags of
   its file have.
9. Writes the genres of a mix with commas between them, rather than on lines
   of their own.
10. Keeps the page of the tracklist of a mix compressed with gzip, as
    `page_gzip`, in place of the `page_cache` text.

The `turnip_views` table has a hash of the views of the kinds, which are made
again (and counted) when a database is opened by a turnip whose views aren't
the same, so they are always as this turnip has them.
