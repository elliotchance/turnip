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
- `turnip mixes` lists the mixes in the database, with filters.
- `turnip tracklists` lists the tracks of each mix as they are played, with
  filters.
- `turnip tracks` lists the tracks of the mixes, with filters.
- `turnip artists` lists the artists of the mixes and tracks, with filters.
- `turnip groupings` lists the groupings of the mixes, with filters.
- `turnip genres` lists the genres of the mixes, with filters.
- `turnip app` starts the web app, which lists the genres, groupings, artists,
  mixes, tracklists and tracks with filters, in tabs that can be added and
  removed.
- `turnip stats` shows the totals of everything in the database.

## Requirements

- [V](https://vlang.io)
- [vsql](https://github.com/elliotchance/vsql). The version is pinned in `v.mod`
  (and `v.mod.lock`), so install it by running `v install` in this directory.
- `ffprobe` and `ffmpeg` (of [FFmpeg](https://ffmpeg.org)) must be in the
  `PATH`. `ffprobe` is used to read the tags and audio properties of the files,
  and `ffmpeg` to read their cover art. The ID3
  frames that it doesn't report (such as the `GRP1` grouping of Apple Music)
  are read by turnip itself.

## Build

```sh
v -o turnip .
```

## Usage

### turnip init

```sh
turnip init [path]
```

Creates a new database. Without `path` it creates `db.turnip` in the current
directory. It's an error if the file already exists.

The new database has a view for each tab of the [app](#turnip-app).

### turnip sync

```sh
turnip sync [--db path] [--force] [path...]
```

Scans each `path` (a file, or a directory that's scanned recursively) for audio
files and adds them to the database. Without a `path` the current directory is
scanned. A file that's already in the database is only read again if its
modified time has changed, so it's cheap to run again. `--force` reads every
file again regardless.

The cover art of each file is read as well. It's made smaller to fit in 256x256
if it's larger than that, and the same cover art of several files is only kept
once.

Each `path` is done in two passes. The first is the audio files. The second is
the cue sheets (`.cue`): for each one, if the audio file that it points to
exists and is in the database, the cue sheet is recorded for that file and its
tracklist is loaded. A cue sheet is read again on every sync, which replaces the
tracklist of its file. The counts of the tracks and artists are calculated at
the end.

The last step of a sync is a `VACUUM`, which keeps the database file small.

`sync` only adds and updates. It never deletes, so a file that has been moved or
removed stays in the database.

The database is `db.turnip` in the current directory, unless `--db` is used.

```sh
turnip init
turnip sync ~/Downloads/mixes
```

### turnip mixes

```sh
turnip mixes [--db path] [filter...] [-set-FIELD=value...]
```

Lists the mixes in the database that match the filter, one per line. Without a
filter it lists all of them. Each line describes the mix rather than the file
that it's in. The first line is the names of the fields:

```text
ID        GROUPING   TRACK  ARTIST          TITLE                    DATE        GENRE                DURATION  TRACKS  LISTENED
3cc2c983  Colorcast  291    Sound Quelle    Colorcast 291            2026        Melodic Progressive      0:56          2026-10-27
7eed0da5  Colorcast  292    Jack Willard    Colorcast 292            2026        Melodic Progressive      1:04
dd669315             1      Sophie Sugar    2010-05-07 Symphony #10  2010-05-07  Mixes/Symphony           1:00      13
a94f6c30             697    Above & Beyond  Group Therapy 697        2026        Trance                   2:00
```

`ID` is a short random ID that turnip gives to each mix when it's first added.
It never changes (also when the file is synced again), so it can be used to
refer to the mix later, such as `turnip mixes id:3cc2c983`.

The order is by grouping, date, track number, album and then title. The mixes
without a grouping are last. The duration is hours and minutes, rounded up to
the next minute. `TRACKS` is how many tracks the mix has from its cue sheet, and it's empty
for a mix without one. `LISTENED` is the date the mix was last listened to (in local
time), and it's empty for a mix that hasn't been.

#### Filters

A filter is made of terms, and a mix has to match all of them:

```sh
turnip mixes date:2026 genre~progressive
```

| Term             | Matches                                            |
| ---------------- | -------------------------------------------------- |
| `field:value`    | The field is exactly the value                     |
| `field~value`    | The field contains the value                       |
| `field!:value`   | The field is not the value                         |
| `field!~value`   | The field doesn't contain the value                |
| `field:from..to` | The field is in the range (that includes both ends) |
| `field>value`    | Also `>=`, `<` and `<=`                            |
| `field:`         | The mix doesn't have the field                     |
| `word`           | Any of the text fields contains the word           |

The fields are `id`, `grouping`, `track`, `track_total`, `disc`, `disc_total`, `artist`, `title`, `album`, `date`, `genre`,
`duration`, `tracks`, `listened`, `comment`, `composer`, `path` and `cover` (the
ID of the cover art, so `cover:` is the mixes that have none). Matching ignores case.

`track` and `disc` are the numbers of the track and the disc from the tags of the
file, and `track_total` and `disc_total` are how many of them the tags say there
are (the `12` of `5/12`). `tracks` is something else: how many tracks are in the
tracklist of the mix.

- A date (`date` and `listened`) is a year, a month or a day, and it matches all
  of that period. So `date:2026` is any day in 2026, and `date:2010-05` is any
  day in May 2010. `listened` is the last time the mix was listened to, so
  `listened:` is the mixes that haven't been.
- Ranges are for `date`, `listened`, `track`, `tracks` and `duration`, and either end can
  be left out: `date:2010..2012-06`, `listened:..2026-10`, `track:290..299`,
  `duration:1:00..`. A duration is `H:MM`, `H:MM:SS` or a number of minutes.
- `>`, `>=`, `<` and `<=` are for the same fields as ranges. For a date that is
  a year or a month, `>` is after the end of that period and `<` is before the
  start of it. So `date>2026` starts on 1 Jan 2027, and `date>=2026` on 1 Jan
  2026. The shell needs `>` and `<` to be quoted: `turnip mixes 'date>=2026'`.
- A word on its own is looked for in the grouping, artist, title, album, date,
  genre, comment and composer.

Every list (genres, groupings, artists, mixes, tracklists and tracks) also has
`love`, which is if it's loved: `love:yes` is what is loved and `love:` is what
isn't. What is loved has a ♥ at the start of its line. Love only exists in the
database (it's not read from or written to the files), nothing is loved until
it's set in the database, and `turnip sync` keeps it. There is no command to set
it yet.

Terms can also be combined with `or`, `not` and parentheses. `not` applies to the
term after it, and `or` separates groups of terms that must all match, so
`a b or c` is `(a b) or c`.

The arguments are joined with spaces, and turnip reads the result. So a value
that has a space or a parenthesis must be in double quotes that reach turnip,
which means putting the whole filter in single quotes. The same goes for a
filter that uses parentheses:

```sh
turnip mixes 'artist:"Above & Beyond" not title~697'
turnip mixes 'grouping:colorcast (listened: or listened:..2026-10)'
```

#### Setting fields

An argument of `-set-FIELD=VALUE` sets a field of every mix that matches the
filter (or of all of them, without a filter), and then lists them as they are
after it:

```sh
turnip mixes "artist~Above title~69" -set-love=true
```

```text
   ID        GROUPING  TRACK  ARTIST          TITLE              DATE  GENRE   DURATION  TRACKS  LISTENED
♥  df33ebba            697    Above & Beyond  Group Therapy 697  2026  Trance      2:00
♥  6f7a601a            698    Above & Beyond  Group Therapy 698  2026  Trance      2:00
♥  fc04acda            699    Above & Beyond  Group Therapy 699  2026  Trance      2:01

3 mixes changed
```

Several fields can be set at once, and a value that is empty removes the field.
The fields that can be set:

| Field      | Value                                 | Where it's set | ID3v2 frame                                    |
| ---------- | ------------------------------------- | -------------- | ---------------------------------------------- |
| `love`     | `true` or `false` (or `yes` and `no`) | The database   |                                                |
| `grouping` | Text                                  | The audio file | `GRP1`, or `TIT1` if the file only has that    |
| `track`    | A number, or `5/12` with its total    | The audio file | The number of `TRCK`                           |
| `track_total` | A number                           | The audio file | The total of `TRCK`                            |
| `disc`     | A number, or `1/2` with its total     | The audio file | The number of `TPOS`                           |
| `disc_total` | A number                            | The audio file | The total of `TPOS`                            |
| `artist`   | Text                                  | The audio file | `TPE1`                                         |
| `title`    | Text                                  | The audio file | `TIT2`                                         |
| `album`    | Text                                  | The audio file | `TALB`                                         |
| `date`     | `YYYY`, `YYYY-MM` or `YYYY-MM-DD`     | The audio file | `TDRC` in ID3v2.4, `TYER` and `TDAT` in ID3v2.3 |
| `genre`    | Text                                  | The audio file | `TCON`                                         |
| `comment`  | Text                                  | The audio file | The `COMM` that has no description             |
| `composer` | Text                                  | The audio file | `TCOM`                                         |

`love` only exists in the database, so setting it doesn't change the audio
files.

The others are from the audio file, and the database only ever has what the
file has. So they are written to the tag of the file first, and then the file is
synced to read them back:

```sh
turnip mixes id:6f7a601a -set-title="Group Therapy 698 !" -set-genre=Trance
```

```text
[1/1] updated /Users/me/mixes/Above & Beyond - Group Therapy 698.mp3
   ID        GROUPING  TRACK  ARTIST          TITLE                DATE  GENRE   DURATION  TRACKS  LISTENED
♥  6f7a601a            698    Above & Beyond  Group Therapy 698 !  2026  Trance      2:00

1 mix changed
```

Only the frames of those fields are changed in the ID3v2 tag: the audio, the
cover art and every other frame are kept as they are, and so is what only the
database has (the ID, love, listens and the tracklist). All of the fields of a
file are written at once. When the tag has room for them only the tag is
written, and otherwise the whole file is written again with a larger tag.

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

What can't be set is the ID, path and duration of a mix, its listens, its
tracklist and its cover art.

### turnip tracklists

```sh
turnip tracklists [--db path] [filter...]
```

Lists the tracks of the tracklists (the cue sheets) of the mixes that match the
filter, one per line. Without a filter it lists all of them. They are in the
order of their mixes and then as they are played:

```text
ID          ARTIST        TITLE          VERSION                     LENGTH  NOTES
d421cbc5-1  Symphony      Intro                                        0:12
d421cbc5-2  Yenn          Monzen         Stoneface & Terminal Remix    5:43
d421cbc5-3  Joel Gershom  Purple Sunset  Dallaz Project Remix          3:50  Track Of The Month
```

`ID` is the ID of the mix and the number of the track in it. The tracks of a mix
are always numbered from 1, whatever their numbers are in the cue sheet.
`LENGTH` is up to the start of the next track (or the end of the mix for the
last track). `NOTES` is what was in square brackets in the cue sheet.

The filter is the same as for [mixes](#filters), with these fields:

- Of the track in the mix: `id`, `track`, `start`, `length` and `notes`.
  `track`, `start` (where the track starts in the mix) and `length` can be used
  with ranges and comparisons. The times are `M:SS`, `H:MM:SS` or a number of
  minutes, so `length>5:30` is longer than 5 minutes and 30 seconds.
- Of the track: `track_id`, `artist`, `title` and `version`.
- Of the mix: `mix_id`, `mix` (the title), `mix_artist`, `grouping`, `album`,
  `date`, `genre`, `duration`, `listened` and `path`.

A word on its own is looked for in the artist, title, version and notes.

```sh
turnip tracklists mix_id:d421cbc5
turnip tracklists artist~aly 'length>7:00'
turnip tracklists track_id:2c6d86e6
```

### turnip tracks

```sh
turnip tracks [--db path] [filter...]
```

Lists the tracks that match the filter, one per line. Without a filter it lists
all of them. A track is an artist, a title and a version from the cue sheets, so
the same track in several mixes is listed once. They are in the order of their
artists and then their titles:

```text
ID        ARTIST           TITLE         VERSION                MIXES
c6393786  ID               ID            ID Remix                   1
4e82c1e7  7 Baltic & Ledo  Taurus        Frank Dueffel Remix        1
2c6d86e6  Sophie Sugar     All For You                              2
2b9f0a11  Sophie Sugar     All For You   Matt Skyer Remix           2
```

`ID` is a short ID that never changes for the track, so it can be used to refer
to it later. `MIXES` is how many mixes have the track in their tracklist.

The title of a track in a cue sheet is split up:

- `VERSION` is the parentheses at the end of the title, so
  `Taurus (Frank Dueffel Remix)` is the title `Taurus` and the version
  `Frank Dueffel Remix`.
- Anything in square brackets, such as `[Tune of the Week]`, is about the track
  in that mix. It's taken out of the title (and the artist) and kept as the
  notes of the track in the tracklist of the mix.
- `ID` is what something that isn't known is written as. An artist or a title
  of `ID` is the same as not having one: it's shown as *ID* (in italics where
  that's possible), and `artist:` and `title:` are the filters for them. The
  same goes for a mix that has no artist.
- A version that starts with `ID`, such as `ID Remix`, is a version that isn't
  known. It's kept as it's written (with the *ID* in italics), because a track
  that has no version is not the same track as one with a version that isn't
  known.

The filter is the same as for [mixes](#filters), with the fields `id`, `artist`,
`title`, `version` and `mixes`. `mixes` can be used with ranges and comparisons.
A word on its own is looked for in the artist, the title and the version.

```sh
turnip tracks 'mixes>1'
turnip tracks artist~aly version~dub
turnip tracks artist:
```

### turnip artists

```sh
turnip artists [--db path] [filter...]
```

Lists the artists, one per line, in the order of their names:

```
NAME            MIXES  TRACKS  NOTES
Above & Beyond      7       0
Sophie Sugar       13       9
Yenn                0       1
```

`MIXES` is how many mixes are by the artist and `TRACKS` is how many tracks (as
`turnip tracks` lists them) are. `NOTES` only exists in the database.

The filter is the same as for [mixes](#filters), with the fields `name`,
`mixes`, `tracks` and `notes`. `mixes` and `tracks` can be used with ranges and
comparisons. A word on its own is looked for in the name and the notes.

```sh
turnip artists 'mixes>0'
turnip artists name~fila or 'tracks>=3'
turnip artists notes:
```

### turnip groupings

```sh
turnip groupings [--db path] [filter...]
```

Lists the groupings, one per line, in the order of their names:

```
NAME         EARLIEST    LATEST  MIXES  LISTENED  TRACKS      SIZE  NOTES
No grouping  2010-05-07  2026       43         0     156    7.4 GB
Colorcast    2026        2026        4         4       0  556.6 MB
```

*No grouping* is the mixes that don't have a grouping. `EARLIEST` and `LATEST`
are the first and last dates of the mixes. `MIXES` is how many mixes have the
grouping, `LISTENED` is how many of those have been listened to (a mix that has
been listened to several times is counted once), `SIZE` is the size of their
files and `TRACKS` is how many tracks are in the tracklists of those mixes (a
track that is in several of them is counted once). `NOTES` only exists in the
database.

The filter is the same as for [mixes](#filters), with the fields `name`,
`earliest`, `latest`, `mixes`, `listened`, `tracks` and `notes`. The dates and the counts
can be used with ranges and comparisons, and `name:` is the mixes that have no
grouping. A word on its own is looked for in the name and the notes.

```sh
turnip groupings 'mixes>=4'
turnip groupings 'latest>=2026'
```

### turnip genres

```sh
turnip genres [--db path] [filter...]
```

Lists the genres of the mixes, one per line, in the order of their names:

```
NAME                 MIXES  LISTENED      SIZE
Melodic Progressive      4         4  556.6 MB
Trance                  22         0    4.6 GB
```

`MIXES` is how many mixes have the genre, `LISTENED` is how many of those have
been listened to (a mix that has been listened to several times is counted once)
and `SIZE` is the size of their files. The mixes that don't have a genre are
listed as *No genre*. The case of a genre is ignored, and the way it's written
the most is shown. The genres are not kept in a table: they are what the mixes
have now.

The filter is the same as for [mixes](#filters), with the fields `name`,
`mixes` and `listened`. `name:` is the mixes that have no genre.

```sh
turnip genres 'mixes>1'
turnip genres name~progressive
```

### turnip app

```sh
turnip app [--db path] [--host address] [--port number]
```

Starts the web app, at <http://127.0.0.1:8080> unless `--host` or `--port` is
used. Only this computer can reach the default address. Use `--host 0.0.0.0` to
let other computers on the network reach it.

The app has a tab for each view. A view is a type of thing, which is shown the
same as its command, with a filter:

| Type         | The same as        |
| ------------ | ------------------ |
| Genres       | `turnip genres`    |
| Groupings    | `turnip groupings` |
| Artists      | `turnip artists`   |
| Mixes        | `turnip mixes`     |
| Tracklists   | `turnip tracklists`|
| Tracks       | `turnip tracks`    |

A new database has a view of everything for each type, in that order. A view is
at `/views/<id>`, and `/` goes to the main view, which is Mixes in a new
database.

Every view has the same layout: the tabs, each with how many things match its
view (such as "Artists (150)"), a filter (see [Filters](#filters)) with the
fields of its type, and a table of what matches. The filter doesn't need any
quotes for the shell here.

The tabs are changed in the app:

- "+" after the tabs is a menu of the types. Choosing one adds a view of
  everything of that type and goes to it. It's named after the type, with a
  number if there is already a tab with that name (such as "Mixes 2").
- "Filter" shows what matches a filter without changing the view, and "Clear"
  (or "Reset", for a view that has a filter) goes back to the filter of the
  view. "Save" makes what is in the filter the filter of the view.
- The current tab has a menu (▾): "Rename…" changes its name, "Set as main tab"
  makes it the view that `/` goes to, and "Close" removes the view. The first
  tab becomes the main one if it was, and the only tab can't be closed.

A count or a name that links to another type (such as the mixes of an artist)
goes to the first view of everything of that type, or the first view of that
type if there isn't one. It's not a link if there is no view of that type.

#### Editing a mix

The app changes a mix by running the same command as from a shell (see
[Setting fields](#setting-fields)), so there is nothing that the app can do to a
mix that the command can't.

"Edit" at the end of a mix opens a page with the fields that can be set, which
are the same as for the command. They are in two groups, so that it's clear what
changes the file: "Audio file" has the fields that are tags of the file, and
"Database only" has the ones that only exist in the database. Each field has
its value now (which stays as it is, for reference), a checkbox and a value to
change it to. Only the fields that are checked are set. Under them, "About the file"
has what can't be changed there, for reference: the ID of the mix, the path of
the file, its size, duration, format, bit rate, sample rate, channels and when
it was modified, its cover (as it's kept), its cue sheet and how many tracks it has, and when the mix was
last listened to. The command is at the top of the page, with the ID of the mix, and
it changes as the fields are checked and edited:

```text
turnip mixes id:6f7a601a -set-love=true -set-title='Group Therapy 698 !'
```

"Save" runs that command and goes back to the list of mixes, and what the
command said is shown if it fails. "Cancel" goes back without changing anything.

#### Titles from 1001Tracklists

The title of a mix can be set to the title of its tracklist on
[1001Tracklists](https://www.1001tracklists.com). The site only answers a
browser, so the page of the tracklist is sent to the app from your browser with
a bookmark:

1. Drag "Send to turnip", at the right of the tabs, to the bookmarks bar. This
   is only needed once (and again if the app is started at another address).
2. "Find" at the end of a mix searches the site for its artist and title in a
   new tab.
3. Open the tracklist of the mix there, and use the bookmark. It sends the page
   to the app, which sets the title of the mix that "Find" was last used on,
   such as "Sound Quelle - Colorcast 291 2026-10-15", and shows that mix.

The title is written to the audio file and synced, the same as
`turnip mixes -set-title` (see [Setting fields](#setting-fields)).

The mixes, the tracklists (which have the cover art of their mix) and the
groupings have their cover art on the left, which is served from `/covers/<id>`.
What is loved has a heart in the column after that, or in the first column of
the lists that have no cover art.

The pages don't have the `ID` columns of the commands, but `id` is still a field
of their filters.

Some values are links that add that value to the filter (such as
`artist:"Sophie Sugar"`), so the results can be narrowed by clicking: the
grouping, artist, title, date and genre of a mix, and the artist and title of a
track (also in a tracklist).

The counts of an artist are links to their mixes and tracks on the other pages,
and the count of the mixes of a grouping or a genre is a link to them, as is the
name of a grouping. The count
of the tracks of a mix is a link to its tracklist, and the count of the mixes of
a track is a link to where it is in the tracklists.

The app opens the database for each page, so it shows what has been synced since
it was started.

### turnip stats

```sh
turnip stats [--db path]
```

Shows the totals of everything in the database:

```text
Mixes:      47
Duration:   63:41 (2.7 days)
Size:       7.9 GB
Artists:    14
Groupings:  1
Genres:     4
Listened:   4 of 47 mixes (6 listens)
```

## Database

The `files` table has one row for each audio file:

| Column         | Type             | Description                                 |
| -------------- | ---------------- | ------------------------------------------- |
| `path`         | VARCHAR          | The absolute path (this is the primary key) |
| `id`           | VARCHAR          | A short random ID that never changes        |
| `title`        | VARCHAR          | Tag                                         |
| `artist`       | VARCHAR          | Tag                                         |
| `album`        | VARCHAR          | Tag                                         |
| `album_artist` | VARCHAR          | Tag                                         |
| `composer`     | VARCHAR          | Tag                                         |
| `genre`        | VARCHAR          | Tag                                         |
| `content_group`| VARCHAR          | The grouping tag (`GROUPING` is reserved)   |
| `release_date` | VARCHAR          | Date tag, as written (often only the year)  |
| `track`        | VARCHAR          | The number of the track tag (the `3` of `3/12`) |
| `track_total`  | VARCHAR          | The total of the track tag (the `12` of `3/12`) |
| `disc`         | VARCHAR          | The number of the disc tag                  |
| `disc_total`   | VARCHAR          | The total of the disc tag                   |
| `comment`      | VARCHAR          | Tag                                         |
| `format`       | VARCHAR          | The codec, such as `mp3` or `flac`          |
| `duration`     | DOUBLE PRECISION | Seconds                                     |
| `bit_rate`     | INTEGER          | Bits per second                             |
| `sample_rate`  | INTEGER          | Hz                                          |
| `channels`     | INTEGER          |                                             |
| `size`         | BIGINT           | Bytes                                       |
| `modified_at`  | BIGINT           | The file's modified time (Unix seconds)     |
| `cue_path`     | VARCHAR          | The cue sheet that points to the file       |
| `track_count`  | INTEGER          | How many tracks it has in `tracklists`      |
| `cover_id`     | VARCHAR          | The `id` of its cover art in `covers`       |

A tag that the file doesn't have is `NULL`.

The `files`, `tracklists`, `tracks`, `artists` and `groupings` tables also have a
`love` column (BOOLEAN), which is if it's loved. The `genres` table only has the
`name` of every genre that a file has had and its `love`: everything else about
a genre is counted from the files.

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
been made smaller if the cover art of the file was larger. They are not of the
cover art that is in the file.

The `tracks` table has every track that has been in a cue sheet. A track is an
artist, a title and a version (the case is ignored, and the first way they were
written is kept), so the same track in several mixes is one row. Like an artist, a track is
added by `turnip sync` and never removed:

| Column      | Type    | Description                                         |
| ----------- | ------- | --------------------------------------------------- |
| `id`        | VARCHAR | Primary key. A short ID that never changes          |
| `artist`    | VARCHAR | The `PERFORMER` of the cue sheet, NULL for `ID`     |
| `title`     | VARCHAR | Without the version and the square brackets, NULL for `ID` |
| `version`   | VARCHAR | The parentheses at the end of the title, NULL for none |
| `mix_count` | INTEGER | How many files have it in their tracklist           |

The `tracklists` table has the tracks of each file in the order they are played,
which are read from its cue sheet:

| Column           | Type             | Description                          |
| ---------------- | ---------------- | ------------------------------------ |
| `path`           | VARCHAR          | The `path` of the file               |
| `track`          | INTEGER          | The position in the tracklist, from 1 |
| `track_id`       | VARCHAR          | The `id` of the track in `tracks`    |
| `start_seconds`  | DOUBLE PRECISION | Where the track starts in the file   |
| `length_seconds` | DOUBLE PRECISION | Up to the next track, or the end     |
| `notes`          | VARCHAR          | What was in square brackets          |

The `artists` table has every artist that a file or a track (the `PERFORMER` in
a cue sheet) has had:

| Column        | Type    | Description                                    |
| ------------- | ------- | ---------------------------------------------- |
| `name`        | VARCHAR | Primary key                                    |
| `mix_count`   | INTEGER | How many files have the artist                 |
| `track_count` | INTEGER | How many rows of `tracks` have the artist      |
| `notes`       | VARCHAR | Only in the database, `turnip sync` keeps them |

An artist is added by `turnip sync` and it's never removed, so an artist stays
(with counts of 0) when no file or track has it any more. The case of a name is
ignored, and the first way that it was written is kept. The counts are
calculated at the end of every `turnip sync`.

The `groupings` table has every grouping that a file has had. The one with an
empty `name` is the files that have no grouping. A grouping is also only added
by `turnip sync`:

| Column          | Type    | Description                                     |
| --------------- | ------- | ----------------------------------------------- |
| `name`          | VARCHAR | Primary key                                     |
| `earliest_date` | VARCHAR | The first `release_date` of its files           |
| `latest_date`   | VARCHAR | The last `release_date` of its files            |
| `mix_count`     | INTEGER | How many files have the grouping                |
| `track_count`   | INTEGER | How many rows of `tracks` are in the tracklists of those files |
| `total_size`    | BIGINT  | The bytes of its files                          |
| `notes`         | VARCHAR | Only in the database, `turnip sync` keeps them  |
| `cover_id`      | VARCHAR | The `id` of its cover art in `covers`           |

The cover art of a grouping is the cover art of the first of its files (in the
order of their paths) that has any, at the first sync where there is one. It's
never changed after that. The files that have no grouping don't have one.

The `listened` table has a row for each time that a file was listened to, so a
file can have many:

| Column        | Type      | Description                    |
| ------------- | --------- | ------------------------------ |
| `path`        | VARCHAR   | The `path` of the file         |
| `listened_at` | TIMESTAMP | When it was listened to (UTC)  |

Listens only exist in the database. They are not read from or written to the
tags of the files, and `turnip sync` does not change them.

The `views` table has the tabs of the [app](#turnip-app):

| Column      | Type    | Description                                          |
| ----------- | ------- | ---------------------------------------------------- |
| `id`        | VARCHAR | Primary key. A short random ID, for `/views/<id>`    |
| `kind`      | VARCHAR | The type: `genres`, `groupings`, `artists`, `mixes`, `tracklists` or `tracks` |
| `name`      | VARCHAR | What its tab is called                               |
| `query`     | VARCHAR | Its filter, which is empty for everything            |
| `tab_order` | INTEGER | The tabs are in this order                           |
| `is_main`   | BOOLEAN | True for the one view that the app opens with        |

The views only exist in the database, and `turnip sync` does not change them.

There are no upgrades of a database yet. A database that was created by an older
turnip is refused, and a new one has to be created with `turnip init` and filled
with `turnip sync`. That loses the listens, the notes, the views and the IDs.
