module main

import os
import rand
import elliotchance.vsql.vsql

// schema_version is which schema a database has, in its turnip table. It
// changes with every change to the schema, as there are no upgrades.
const schema_version = 1

// schema is run by init_db to create a new database.
const schema = [
	'CREATE TABLE turnip (version INTEGER NOT NULL, PRIMARY KEY (version))',
	'CREATE TABLE files (
		path VARCHAR NOT NULL,
		id VARCHAR,
		title VARCHAR,
		artist VARCHAR,
		album VARCHAR,
		album_artist VARCHAR,
		composer VARCHAR,
		genre VARCHAR,
		content_group VARCHAR,
		release_date VARCHAR,
		track VARCHAR,
		track_total VARCHAR,
		disc VARCHAR,
		disc_total VARCHAR,
		comment VARCHAR,
		format VARCHAR,
		duration DOUBLE PRECISION,
		bit_rate INTEGER,
		sample_rate INTEGER,
		channels INTEGER,
		size BIGINT,
		modified_at BIGINT,
		cue_path VARCHAR,
		track_count INTEGER,
		cover_id VARCHAR,
		love BOOLEAN,
		PRIMARY KEY (path)
	)',
	covers_table,
	genres_table,
	listened_table,
	tracks_table,
	tracklists_table,
	artists_table,
	groupings_table,
	views_table,
]

// covers_table has the cover art of the files, which sync reads from them. The
// ID of a cover is from its image, so the files that have the same cover art
// have the same cover. data is the image in Base64, as there are no binary
// columns, and it's no larger than cover_size. format, size (in bytes), width
// and height are of that image as it's kept, not of the cover art that was in
// the file. A cover is never removed.
const covers_table = 'CREATE TABLE covers (
	id VARCHAR NOT NULL,
	content_type VARCHAR NOT NULL,
	format VARCHAR NOT NULL,
	size INTEGER NOT NULL,
	width INTEGER NOT NULL,
	height INTEGER NOT NULL,
	data VARCHAR NOT NULL,
	PRIMARY KEY (id)
)'

// listened_table has a row for each time that a file was listened to. It only
// exists in the database: it is not read from or written to the files, and sync
// does not touch it. The times are UTC.
const listened_table = 'CREATE TABLE listened (
	path VARCHAR NOT NULL,
	listened_at TIMESTAMP NOT NULL,
	PRIMARY KEY (path, listened_at)
)'

// init_db creates a new database at path. It's an error if path already exists.
fn init_db(path string) ! {
	if os.exists(path) {
		return error('${path} already exists')
	}

	mut db := vsql.open(path)!
	defer {
		db.close()
	}

	for stmt in schema {
		db.query(stmt)!
	}
	db.query('INSERT INTO turnip (version) VALUES (${schema_version})')!
	add_default_views(mut db)!
}

// tracks_table has every track that has been in a cue sheet. A track is an
// artist, a title and a version (without their case, see TrackName), so the
// same track in several mixes is one row. A track without an artist is one that
// isn't known ("ID"). A track is added by sync and never removed, and its ID never
// changes. mix_count is how many files have the track in their tracklist now,
// which set_track_mix_counts calculates.
const tracks_table = 'CREATE TABLE tracks (
	id VARCHAR NOT NULL,
	artist VARCHAR,
	title VARCHAR,
	version VARCHAR,
	mix_count INTEGER,
	love BOOLEAN,
	PRIMARY KEY (id)
)'

// tracklists_table has the tracks of each file in the order they are played,
// which sync reads from the cue sheet that points to the file. track is the
// position in the tracklist (from 1, whatever the numbers in the cue sheet are)
// and track_id is the track in the tracks table. notes
// is what was in square brackets in the cue sheet, such as "Tune of the Week".
const tracklists_table = 'CREATE TABLE tracklists (
	path VARCHAR NOT NULL,
	track INTEGER NOT NULL,
	track_id VARCHAR NOT NULL,
	start_seconds DOUBLE PRECISION NOT NULL,
	length_seconds DOUBLE PRECISION,
	notes VARCHAR,
	love BOOLEAN,
	PRIMARY KEY (path, track)
)'

// artists_table has the name of every artist that a file or a track (the
// PERFORMER of a cue sheet) has had. An artist is added by sync and never
// removed, so an artist stays when no file or track has it any more.
//
// mix_count and track_count are how many files and tracks have the artist now,
// which set_artist_counts calculates. notes only exists in the database.
const artists_table = 'CREATE TABLE artists (
	name VARCHAR NOT NULL,
	mix_count INTEGER,
	track_count INTEGER,
	notes VARCHAR,
	love BOOLEAN,
	PRIMARY KEY (name)
)'

// genres_table has the name of every genre that a file has had, which is only
// to keep what isn't from the files: if the genre is loved. What is shown for a
// genre is counted from the files.
const genres_table = 'CREATE TABLE genres (
	name VARCHAR NOT NULL,
	love BOOLEAN,
	PRIMARY KEY (name)
)'

// is_loved is if a love column is true. Love only exists in the database: it's
// not from the files, and a sync keeps it.
fn is_loved(love vsql.Value) bool {
	return !love.is_null && love.bool_value() == .is_true
}

// love_text is the text of love for a filter, which is "yes" or nothing.
fn love_text(love bool) string {
	return if love { 'yes' } else { '' }
}

// shown_love is love as it's printed.
fn shown_love(love bool) string {
	return if love { '♥' } else { '' }
}

// groupings_table has the name of every grouping that a file has had. Like an
// artist, a grouping is added by sync and never removed. The grouping with an
// empty name is the files that have no grouping.
//
// mix_count is how many files have the grouping now, earliest_date and
// latest_date are the first and last dates of those files, total_size is the
// bytes of them, and track_count is how many tracks (of the tracks table) are
// in their tracklists.
// set_grouping_counts calculates them. notes only exists in the database.
// cover_id is the cover art of the grouping, see set_grouping_covers.
const groupings_table = 'CREATE TABLE groupings (
	name VARCHAR NOT NULL,
	earliest_date VARCHAR,
	latest_date VARCHAR,
	mix_count INTEGER,
	track_count INTEGER,
	total_size BIGINT,
	notes VARCHAR,
	cover_id VARCHAR,
	love BOOLEAN,
	PRIMARY KEY (name)
)'

// file_id_len is the length of an ID. As 8 hex digits (the same as the first part of
// a UUID) there are 4 billion of them, and new_id never returns one twice.
const file_id_len = 8

// new_id returns a random ID for a file that isn't in ids, and adds it to ids.
// The ID of a file never changes, so it can be used to refer to it later.
fn new_id(mut ids map[string]bool) string {
	for {
		id := rand.hex(file_id_len)
		if id !in ids {
			ids[id] = true
			return id
		}
	}
	return ''
}

// file_ids returns the IDs that are in use.
fn file_ids(mut db vsql.Connection) !map[string]bool {
	mut ids := map[string]bool{}
	for row in db.query('SELECT id FROM files WHERE id IS NOT NULL')! {
		ids[row.get_string('ID')!] = true
	}

	return ids
}

// table_names returns the names in the artists or groupings table, in lower
// case.
fn table_names(mut db vsql.Connection, table string) !map[string]bool {
	mut names := map[string]bool{}
	for row in db.query('SELECT name FROM ${table}')! {
		names[row.get_string('NAME')!.to_lower()] = true
	}

	return names
}

// add_name adds an artist, a grouping or a genre to its table if it's not in names (see
// table_names) already. The case is ignored, so the first way that a name is
// written is kept. There is no artist without a name, but there is such a
// grouping.
fn add_name(mut db vsql.Connection, table string, mut names map[string]bool, name string) ! {
	if (name == '' && table != 'groupings') || name.to_lower() in names {
		return
	}

	mut insert := db.prepare('INSERT INTO ${table} (name, love) VALUES (?, ?)')!
	insert.query({
		'?1': vsql.new_varchar_value(name)
		'?2': vsql.new_boolean_value(false)
	})!
	names[name.to_lower()] = true
}

// set_artist_counts sets how many files and tracks (of the tracks table, so the
// same track in several mixes is one) each artist has. The case of a name is
// ignored, as it is when an artist is added.
fn set_artist_counts(mut db vsql.Connection) ! {
	mut mixes := map[string]int{}
	for row in db.query('SELECT artist FROM files WHERE artist IS NOT NULL')! {
		mixes[row.get_string('ARTIST')!.to_lower()]++
	}
	mut tracks := map[string]int{}
	for row in db.query('SELECT artist FROM tracks WHERE artist IS NOT NULL')! {
		tracks[row.get_string('ARTIST')!.to_lower()]++
	}

	// Only the artists that have changed, so that a sync of nothing new doesn't
	// write every artist again.
	mut changed := []string{}
	for row in db.query('SELECT name, mix_count, track_count FROM artists')! {
		name := row.get_string('NAME')!
		mix_count := row.get('MIX_COUNT')!
		track_count := row.get('TRACK_COUNT')!
		if mix_count.is_null || track_count.is_null
			|| mix_count.int_value() != mixes[name.to_lower()]
			|| track_count.int_value() != tracks[name.to_lower()] {
			changed << name
		}
	}

	mut update := db.prepare('UPDATE artists SET mix_count = ?, track_count = ? WHERE name = ?')!
	for name in changed {
		update.query({
			'?1': vsql.new_integer_value(mixes[name.to_lower()])
			'?2': vsql.new_integer_value(tracks[name.to_lower()])
			'?3': vsql.new_varchar_value(name)
		})!
	}
}

// set_grouping_counts sets how many files each grouping has, the earliest and
// latest dates of those files, and how many tracks are in their tracklists. A
// track that is in several of them is counted once. The grouping with an empty
// name is the files that have no grouping.
fn set_grouping_counts(mut db vsql.Connection) ! {
	mut grouping_of := map[string]string{}
	mut mixes := map[string]int{}
	mut earliest := map[string]string{}
	mut latest := map[string]string{}
	mut sizes := map[string]i64{}
	for row in db.query('SELECT path, content_group, release_date, size FROM files')! {
		content_group := row.get('CONTENT_GROUP')!
		grouping := string_or_empty(content_group.is_null, content_group.string_value()).to_lower()
		grouping_of[row.get_string('PATH')!] = grouping
		mixes[grouping]++
		sizes[grouping] += row.get('SIZE')!.int_value()

		// A date is a year, a month or a day, which are in order as text.
		release_date := row.get('RELEASE_DATE')!
		date := string_or_empty(release_date.is_null, release_date.string_value())
		if date != '' {
			if grouping !in earliest || date < earliest[grouping] {
				earliest[grouping] = date
			}
			if grouping !in latest || date > latest[grouping] {
				latest[grouping] = date
			}
		}
	}
	mut seen := map[string]bool{}
	mut tracks := map[string]int{}
	for row in db.query('SELECT path, track_id FROM tracklists')! {
		grouping := grouping_of[row.get_string('PATH')!] or { continue }
		pair := '${row.get_string('TRACK_ID')!} ${grouping}'
		if !seen[pair] {
			seen[pair] = true
			tracks[grouping]++
		}
	}

	// Only the groupings that have changed.
	mut changed := []string{}
	for row in db.query('SELECT name, mix_count, track_count, earliest_date, latest_date, total_size FROM groupings')! {
		name := row.get_string('NAME')!
		key := name.to_lower()
		mix_count := row.get('MIX_COUNT')!
		track_count := row.get('TRACK_COUNT')!
		earliest_date := row.get('EARLIEST_DATE')!
		latest_date := row.get('LATEST_DATE')!
		total_size := row.get('TOTAL_SIZE')!
		if mix_count.is_null || track_count.is_null || mix_count.int_value() != mixes[key]
			|| track_count.int_value() != tracks[key]
			|| string_or_empty(earliest_date.is_null, earliest_date.string_value()) != earliest[key]
			|| string_or_empty(latest_date.is_null, latest_date.string_value()) != latest[key]
			|| total_size.is_null || total_size.int_value() != sizes[key] {
			changed << name
		}
	}

	mut update := db.prepare('UPDATE groupings SET mix_count = ?, track_count = ?, earliest_date = ?,
		latest_date = ?, total_size = ? WHERE name = ?')!
	for name in changed {
		key := name.to_lower()
		update.query({
			'?1': vsql.new_integer_value(mixes[key])
			'?2': vsql.new_integer_value(tracks[key])
			'?3': tag_value(earliest[key])
			'?4': tag_value(latest[key])
			'?5': vsql.new_bigint_value(sizes[key])
			'?6': vsql.new_varchar_value(name)
		})!
	}
}

// set_grouping_covers gives a cover to each grouping that doesn't have one,
// which is the cover of the first of its files (in the order of their paths)
// that has one. The cover of a grouping is never changed after that. The files
// that have no grouping are not a grouping that has a cover.
fn set_grouping_covers(mut db vsql.Connection) ! {
	mut without := []string{}
	for row in db.query('SELECT name FROM groupings WHERE cover_id IS NULL')! {
		name := row.get_string('NAME')!
		if name != '' {
			without << name
		}
	}
	if without.len == 0 {
		return
	}

	mut first := map[string]string{}
	for row in db.query('SELECT content_group, cover_id FROM files
		WHERE content_group IS NOT NULL AND cover_id IS NOT NULL ORDER BY path')! {
		grouping := row.get_string('CONTENT_GROUP')!.to_lower()
		if grouping !in first {
			first[grouping] = row.get_string('COVER_ID')!
		}
	}

	mut update := db.prepare('UPDATE groupings SET cover_id = ? WHERE name = ?')!
	for name in without {
		cover := first[name.to_lower()] or { continue }
		update.query({
			'?1': vsql.new_varchar_value(cover)
			'?2': vsql.new_varchar_value(name)
		})!
	}
}

// listened_paths returns the paths of the files that have been listened to.
fn listened_paths(mut db vsql.Connection) !map[string]bool {
	mut paths := map[string]bool{}
	for row in db.query('SELECT path FROM listened')! {
		paths[row.get_string('PATH')!] = true
	}

	return paths
}

// track_key is what makes a track the same as another one.
fn track_key(artist string, title string, version string) string {
	return '${artist.to_lower()}\x01${title.to_lower()}\x01${version.to_lower()}'
}

// track_ids returns the ID of every track by its key (see track_key).
fn track_ids(mut db vsql.Connection) !map[string]string {
	mut ids := map[string]string{}
	for row in db.query('SELECT id, artist, title, version FROM tracks')! {
		artist := row.get('ARTIST')!
		title := row.get('TITLE')!
		version := row.get('VERSION')!
		key := track_key(string_or_empty(artist.is_null, artist.string_value()), string_or_empty(title.is_null,
			title.string_value()), string_or_empty(version.is_null, version.string_value()))
		ids[key] = row.get_string('ID')!
	}

	return ids
}

// add_track returns the ID of a track, which is added if it's not in known (see
// track_ids) already. The first way that the artist, title and version were
// written is kept.
fn add_track(mut db vsql.Connection, mut known map[string]string, name TrackName) !string {
	key := track_key(name.artist, name.title, name.version)
	if key in known {
		return known[key]
	}

	mut used := map[string]bool{}
	for _, id in known {
		used[id] = true
	}
	id := new_id(mut used)
	mut insert := db.prepare('INSERT INTO tracks (id, artist, title, version, mix_count, love) VALUES (?, ?, ?, ?, 0, ?)')!
	insert.query({
		'?1': vsql.new_varchar_value(id)
		'?2': tag_value(name.artist)
		'?3': tag_value(name.title)
		'?4': tag_value(name.version)
		'?5': vsql.new_boolean_value(false)
	})!
	known[key] = id

	return id
}

// set_track_mix_counts sets how many files have each track in their tracklist.
// A track that is in a tracklist twice is counted once.
fn set_track_mix_counts(mut db vsql.Connection) ! {
	mut files := map[string]bool{}
	for row in db.query('SELECT path FROM files')! {
		files[row.get_string('PATH')!] = true
	}
	mut seen := map[string]bool{}
	mut counts := map[string]int{}
	for row in db.query('SELECT path, track_id FROM tracklists')! {
		path := row.get_string('PATH')!
		id := row.get_string('TRACK_ID')!
		pair := '${id} ${path}'
		if files[path] && !seen[pair] {
			seen[pair] = true
			counts[id]++
		}
	}

	// Only the tracks that have changed.
	mut changed := []string{}
	for row in db.query('SELECT id, mix_count FROM tracks')! {
		id := row.get_string('ID')!
		mix_count := row.get('MIX_COUNT')!
		if mix_count.is_null || mix_count.int_value() != counts[id] {
			changed << id
		}
	}

	mut update := db.prepare('UPDATE tracks SET mix_count = ? WHERE id = ?')!
	for id in changed {
		update.query({
			'?1': vsql.new_integer_value(counts[id])
			'?2': vsql.new_varchar_value(id)
		})!
	}
}

// open_db opens a database that was created with init_db.
fn open_db(path string) !&vsql.Connection {
	if !os.exists(path) {
		return error('${path} does not exist, create it with: turnip init ${path}')
	}

	mut db := vsql.open(path)!
	check_db(mut db) or {
		db.close()
		return error('${path}: ${err.msg()}')
	}

	return db
}

// check_db is an error for a database that isn't from this version of turnip.
// There are no upgrades: everything but the listens and the notes is read from
// the files again by a sync into a new database.
fn check_db(mut db vsql.Connection) ! {
	wrong := 'is not a database of this version of turnip, create a new one with: turnip init'
	// This is on every open, so it has to be quick. Looking at the columns in
	// information_schema is not.
	rows := db.query('SELECT version FROM turnip') or { return error(wrong) }
	for row in rows {
		if row.get_int('VERSION')! == schema_version {
			return
		}
	}

	return error(wrong)
}
