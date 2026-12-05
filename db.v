module main

import os
import rand
import crypto.sha256
import elliotchance.vsql.vsql

// migrations change the schema of a database, in their order. The turnip
// table has how many of them a database has had (its version), so a database
// that was made by an older turnip has the rest of them when it's opened, and
// a new one has all of them from the first. A migration is never changed once
// there is a database that has had it: a change to the schema is a new one at
// the end. The views of the kinds aren't of a migration: they are made again
// whenever they are not what this turnip has (see migrate).
fn migrations() []fn (mut vsql.Connection) ! {
	return [migration_1]
}

// migration_1 makes every table, and the default views of the app.
fn migration_1(mut db vsql.Connection) ! {
	for stmt in schema {
		db.query(stmt)!
	}
	for name, _ in url_tables {
		db.query(url_table(name))!
	}
	for name, on in indexes {
		db.query('CREATE INDEX ${name} ON ${on}')!
	}
	for name, _ in url_tables {
		if key := url_key(name) {
			db.query('CREATE INDEX ${name}_key ON ${name} (${key})')!
		}
	}
	db.query(turnip_views_table)!
	add_default_views(mut db)!
}

// turnip_views_table keeps what the views of the kinds are (see views_hash),
// so that they are made again when they change.
const turnip_views_table = 'CREATE TABLE turnip_views (hash VARCHAR NOT NULL, PRIMARY KEY (hash))'

// track_labels_table has the labels of each track, which is a set: a track
// has a label once, whatever its case (see add_track_label). They are from the
// cue sheets and the tracklists, or set (see set_related).
const track_labels_table = 'CREATE TABLE track_labels (
	track_id VARCHAR NOT NULL,
	label VARCHAR NOT NULL,
	label_key VARCHAR GENERATED ALWAYS AS (${name_key('label')}),
	added_time TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP NOT NULL,
	PRIMARY KEY (track_id, label)
)'

// label_separator is between the labels of a track where they are written
// together, such as "DRUMCODE / ARMADA", as 1001Tracklists does.
const label_separator = ' / '

// split_labels are the labels that are written together (see
// label_separator), such as in the square brackets of a tracklist.
fn split_labels(text string) []string {
	return text.split(label_separator).map(it.trim_space()).filter(it != '')
}

// add_track_label adds a label to the labels of a track, unless it has it
// already (known, as "<track ID> <label in lower case>"), and to the labels
// (see add_name).
fn add_track_label(mut db vsql.Connection, mut known map[string]bool, mut labels map[string]bool, track_id string, label string) ! {
	key := '${track_id} ${label.to_lower()}'
	if key in known {
		return
	}
	mut insert := db.prepare('INSERT INTO track_labels (track_id, label) VALUES (?, ?)')!
	insert.query({
		'?1': vsql.new_varchar_value(track_id)
		'?2': vsql.new_varchar_value(label)
	})!
	known[key] = true
	add_name(mut db, 'labels', mut labels, label)!
}

// schema is the tables that migration_1 makes, before the tables of
// url_tables.
//
// No column of them is NULL (other than the row_count of a view, which is none
// when its query fails), so what has no value is empty (or 0, or false) and
// = '' finds it, such as WHERE mix_grouping = ''. That is also the default of
// what a row is added without. So a track whose artist isn't known (ID) has
// the artist '', and a mix without a cue sheet has the cue_path ''.
const schema = [
	mixes_table,
	covers_table,
	genres_table,
	listened_table,
	tracks_table,
	tracklists_table,
	artists_table,
	groupings_table,
	labels_table,
	track_labels_table,
	views_table,
	fields_table,
	settings_table,
]

// Each kind (see kinds) is a view of the same name, such as mixes, on top of a
// table that has what is stored of it, such as mixes_data. What isn't stored is
// calculated by the view from the other tables whenever it's queried, such as
// how many mixes an artist has, so it's always right. A query is of the view,
// and what is changed is changed in the table.
//
// A name (such as an artist) is without its case, so the tables that have the
// names have generated columns of them in lower case (the ones that end with
// _key), with indexes, that the views find them by.

// data_table is the table that has what is stored of a kind.
fn data_table(kind string) string {
	return '${kind}_data'
}

// mixes_table has a row for each audio file, which is a mix. Most of it is read
// from the file by sync. What isn't: id (which never changes), love, episode,
// location and the cue sheet (from the cue sheet that points to the file).
//
// cover_id is the cover in the covers table, which is a small copy of the cover
// art. cover_format, cover_size (in bytes), cover_width and cover_height are of
// the cover art as it is in the file.
//
// tracklist is the text of its tracklist (see tracklist_text.v), which
// set_derived makes from the tracklists, as SQL can't write it.
//
// name is the name of the mix, such as "Colorcast 291: Guest Mix", which only
// exists in the database. new_path is where turnip organize would move it to
// (see set_new_paths).
//
// cue_modified_time is the modified time of the cue sheet when it was last
// loaded, which is the only way that a sync knows that a cue sheet has changed
// on disk: one with the same time is skipped. It's 0 until one is loaded, and
// when the audio file is read again (as it's added again), so then the cue
// sheet is loaded again too.
//
// The names of the columns are what the views have (see kinds). GROUPING and
// DATE are words that SQL keeps for itself, so they are in quotes here (see
// quoted_name).
const mixes_table = 'CREATE TABLE mixes_data (
	path VARCHAR NOT NULL,
	id VARCHAR DEFAULT \'\' NOT NULL,
	title VARCHAR DEFAULT \'\' NOT NULL,
	artist VARCHAR DEFAULT \'\' NOT NULL,
	album VARCHAR DEFAULT \'\' NOT NULL,
	album_artist VARCHAR DEFAULT \'\' NOT NULL,
	composer VARCHAR DEFAULT \'\' NOT NULL,
	genre VARCHAR DEFAULT \'\' NOT NULL,
	"GROUPING" VARCHAR DEFAULT \'\' NOT NULL,
	"DATE" VARCHAR DEFAULT \'\' NOT NULL,
	track_number INTEGER DEFAULT 0 NOT NULL,
	track_total INTEGER DEFAULT 0 NOT NULL,
	disc_number INTEGER DEFAULT 0 NOT NULL,
	disc_total INTEGER DEFAULT 0 NOT NULL,
	comment VARCHAR DEFAULT \'\' NOT NULL,
	format VARCHAR DEFAULT \'\' NOT NULL,
	duration DOUBLE PRECISION DEFAULT 0 NOT NULL,
	bit_rate INTEGER DEFAULT 0 NOT NULL,
	sample_rate INTEGER DEFAULT 0 NOT NULL,
	channels INTEGER DEFAULT 0 NOT NULL,
	size BIGINT DEFAULT 0 NOT NULL,
	audio_modified_time BIGINT DEFAULT 0 NOT NULL,
	cue_path VARCHAR DEFAULT \'\' NOT NULL,
	cue_modified_time BIGINT DEFAULT 0 NOT NULL,
	cover_id VARCHAR DEFAULT \'\' NOT NULL,
	cover_format VARCHAR DEFAULT \'\' NOT NULL,
	cover_size INTEGER DEFAULT 0 NOT NULL,
	cover_width INTEGER DEFAULT 0 NOT NULL,
	cover_height INTEGER DEFAULT 0 NOT NULL,
	loved BOOLEAN DEFAULT FALSE NOT NULL,
	episode VARCHAR DEFAULT \'\' NOT NULL,
	location VARCHAR DEFAULT \'\' NOT NULL,
	tracklist VARCHAR DEFAULT \'\' NOT NULL,
	name VARCHAR DEFAULT \'\' NOT NULL,
	new_path VARCHAR DEFAULT \'\' NOT NULL,
	artist_key VARCHAR GENERATED ALWAYS AS (${name_key('artist')}),
	album_artist_key VARCHAR GENERATED ALWAYS AS (${name_key('album_artist')}),
	genre_key VARCHAR GENERATED ALWAYS AS (${name_key('genre')}),
	grouping_key VARCHAR GENERATED ALWAYS AS (${name_key('"GROUPING"')}),
	${timestamps}
	PRIMARY KEY (path)
)'

// timestamps are the columns of when a row of a table of a kind was added and
// when it was last changed, which are set by vsql when it's added and by
// turnip whenever it's changed (see modified). They are UTC, as a time of the
// listened table is.
const timestamps = 'added_time TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP NOT NULL,
	modified_time TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP NOT NULL,'

// modified is what an UPDATE of a table of a kind sets as well as what it
// changes.
const modified = 'modified_time = CURRENT_TIMESTAMP'

// local_time is the expression of a time as the local date and time, as text
// that is in order (such as "2026-12-06 19:50:32"), which a query can compare
// with text such as '2026-12'.
fn local_time(time string) string {
	return 'SUBSTRING(CAST(${time} AT LOCAL AS VARCHAR(50)) FROM 12 FOR 19)'
}

// name_key is the expression of a generated column of a name in lower case,
// where what has none is the empty name. The genres and the groupings have
// such a name, which is the mixes without one.
fn name_key(column string) string {
	return "LOWER(TRIM(COALESCE(${column}, '')))"
}

// indexes are the indexes that the views join with, by their tables.
const indexes = {
	'mixes_data_artist':       'mixes_data (artist_key)'
	'mixes_data_album_artist': 'mixes_data (album_artist_key)'
	'mixes_data_genre':        'mixes_data (genre_key)'
	'mixes_data_grouping':     'mixes_data (grouping_key)'
	'tracks_data_artist':      'tracks_data (artist_key)'
	'tracklists_data_track':   'tracklists_data (track_id)'
	'track_labels_track':      'track_labels (track_id)'
	'track_labels_label':      'track_labels (label_key)'
}

// url_tables are the tables that have the addresses (such as a page of the
// artist, or where a mix is from) of what is in another table, with the column
// that says which one it is for (a name without its case, which has a key as the
// tables of the kinds do, see url_key). They only
// exist in the database, and nothing fills them yet. Each of the views that
// they are for has url_count and urls, which are how many addresses it has and
// the addresses themselves (one per line, in their order). Those of a row of
// the tracklists are the ones of its track.
const url_tables = {
	'mix_urls':      'mix_id'
	'track_urls':    'track_id'
	'artist_urls':   'artist'
	'grouping_urls': 'grouping'
	'genre_urls':    'genre'
	'label_urls':    'label'
}

// url_table is the statement that creates one of url_tables.
fn url_table(name string) string {
	of := url_tables[name]

	key := if key_of := url_key(name) {
		'\n\t${key_of} VARCHAR GENERATED ALWAYS AS (${name_key(quoted_name(of))}),'
	} else {
		''
	}

	return 'CREATE TABLE ${name} (
	${quoted_name(of)} VARCHAR NOT NULL,
	url VARCHAR NOT NULL,
	notes VARCHAR DEFAULT \'\' NOT NULL,${key}
	PRIMARY KEY (${quoted_name(of)}, url)
)'
}

// read_track_labels are the labels of a track (see track_labels_table), in
// their order.
fn read_track_labels(mut db vsql.Connection, id string) ![]string {
	mut find := db.prepare('SELECT label FROM track_labels WHERE track_id = ? ORDER BY label')!
	mut labels := []string{}
	for row in find.query({
		'?1': vsql.new_varchar_value(id)
	})! {
		labels << row.get_string('LABEL')!
	}

	return labels
}

// cue_state is what each track has that is in cue sheets (its labels and its
// addresses), by its ID, so that what changed can be found (see
// rewrite_changed).
fn cue_state(mut db vsql.Connection) !map[string]string {
	mut state := map[string]string{}
	for row in db.query('SELECT track_id, label FROM track_labels ORDER BY track_id, label')! {
		id := row.get_string('TRACK_ID')!
		state[id] = state[id] + 'label ' + row.get_string('LABEL')! + '\n'
	}
	for row in db.query('SELECT track_id, url FROM track_urls ORDER BY track_id, url')! {
		id := row.get_string('TRACK_ID')!
		state[id] = state[id] + 'url ' + row.get_string('URL')! + '\n'
	}

	return state
}

// read_urls are the addresses of an ID (a mix or a track) in one of
// url_tables, in their order.
fn read_urls(mut db vsql.Connection, table string, id string) ![]string {
	of := quoted_name(url_tables[table])
	mut find := db.prepare('SELECT url FROM ${table} WHERE ${of} = ? ORDER BY url')!
	mut urls := []string{}
	for row in find.query({
		'?1': vsql.new_varchar_value(id)
	})! {
		urls << row.get_string('URL')!
	}

	return urls
}

// url_key is the generated column of one of url_tables that is for a name,
// which has the name in lower case, and none for one that is for an ID.
fn url_key(name string) ?string {
	of := url_tables[name]
	if of.ends_with('_id') {
		return none
	}

	return '${of}_key'
}

// covers_table has the cover art of the files, which sync reads from them. The
// ID of a cover is from its image, so the files that have the same cover art
// have the same cover. data is the image in Base64, as there are no binary
// columns, and it's no larger than cover_size. format, size (in bytes), width
// and height are of that image as it's kept, not of the cover art that was in
// the file (which is on the mix). A cover is never removed.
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
// does not touch it. The times are UTC (see listened_value).
const listened_table = 'CREATE TABLE listened (
	path VARCHAR NOT NULL,
	listened_time TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (path, listened_time)
)'

// listened_value is a time of the listened table, from a UTC time such as
// "2026-11-20 12:00:00.123456".
fn listened_value(utc string) !vsql.Value {
	return vsql.new_timestamp_value('${utc}+00:00')
}

// init_db creates a new database at path, which has every migration. It's an
// error if path already exists.
fn init_db(path string) ! {
	if os.exists(path) {
		return error('${path} already exists')
	}

	mut db := vsql.open(path)!
	defer {
		db.close()
	}
	db.query('CREATE TABLE turnip (version INTEGER NOT NULL, PRIMARY KEY (version))')!
	db.query('INSERT INTO turnip (version) VALUES (0)')!
	migrate(mut db)!
}

// tracks_table has every track that has been in a cue sheet. A track is an
// artist, a title and a version (without their case, see TrackName), so the
// same track in several mixes is one row. A track without an artist is one that
// isn't known ("ID"). A track is added by sync and never removed, and its ID never
// changes.
const tracks_table = 'CREATE TABLE tracks_data (
	id VARCHAR NOT NULL,
	artist VARCHAR DEFAULT \'\' NOT NULL,
	title VARCHAR DEFAULT \'\' NOT NULL,
	version VARCHAR DEFAULT \'\' NOT NULL,
	loved BOOLEAN DEFAULT FALSE NOT NULL,
	artist_key VARCHAR GENERATED ALWAYS AS (${name_key('artist')}),
	${timestamps}
	PRIMARY KEY (id)
)'

// tracklists_table has the tracks of each file in the order they are played,
// which sync reads from the cue sheet that points to the file. track_number is the
// position in the tracklist (from 1, whatever the numbers in the cue sheet are)
// and track_id is the track in the tracks table. notes is the comment of the
// track in the mix (REM COMMENT in the cue sheet, or what was in curly brackets
// of its title, such as "Tune of the Week"), and label is its label (REM LABEL).
// start_time is always there: one that the cue sheet doesn't have is estimated
// (see estimate_starts), as is one that it says is (REM ESTIMATED), and then
// estimated is true. The view has the rest from the track and the mix.
const tracklists_table = 'CREATE TABLE tracklists_data (
	mix_path VARCHAR NOT NULL,
	track_number INTEGER NOT NULL,
	track_id VARCHAR NOT NULL,
	start_time DOUBLE PRECISION NOT NULL,
	duration DOUBLE PRECISION DEFAULT 0 NOT NULL,
	notes VARCHAR DEFAULT \'\' NOT NULL,
	label VARCHAR DEFAULT \'\' NOT NULL,
	estimated BOOLEAN DEFAULT FALSE NOT NULL,
	loved BOOLEAN DEFAULT FALSE NOT NULL,
	${timestamps}
	PRIMARY KEY (mix_path, track_number)
)'

// artists_table has the name of every artist that a file (as its artist or its
// album artist) or a track (the PERFORMER of a cue sheet) has had. An artist is
// added by sync and never removed, so an artist stays when no file or track has
// it any more. notes only exists in the database.
const artists_table = 'CREATE TABLE artists_data (
	name VARCHAR NOT NULL,
	notes VARCHAR DEFAULT \'\' NOT NULL,
	loved BOOLEAN DEFAULT FALSE NOT NULL,
	${timestamps}
	PRIMARY KEY (name)
)'

// genres_table has the name of every genre that a file has had. Like an
// artist, a genre is added by sync and never removed, and the first way that it
// was written is its name. The genre with an empty name is the files that have
// no genre.
const genres_table = 'CREATE TABLE genres_data (
	name VARCHAR NOT NULL,
	loved BOOLEAN DEFAULT FALSE NOT NULL,
	${timestamps}
	PRIMARY KEY (name)
)'

// labels_table has the name of every label that a file or a track of a
// tracklist has had. Like an artist, a label is added by sync and never
// removed. notes only exists in the database.
const labels_table = 'CREATE TABLE labels_data (
	name VARCHAR NOT NULL,
	notes VARCHAR DEFAULT \'\' NOT NULL,
	loved BOOLEAN DEFAULT FALSE NOT NULL,
	${timestamps}
	PRIMARY KEY (name)
)'

// is_loved is if a love column is true. Love only exists in the database: it's
// not from the files, and a sync keeps it.
fn is_loved(loved vsql.Value) bool {
	return !loved.is_null && loved.bool_value() == .is_true
}

// shown_love is love as it's printed.
fn shown_love(loved bool) string {
	return if loved { '♥' } else { '' }
}

// groupings_table has the name of every grouping that a file has had. Like an
// artist, a grouping is added by sync and never removed. The grouping with an
// empty name is the files that have no grouping. notes only exists in the
// database, and cover_id is the cover art of the grouping, see
// set_grouping_covers.
const groupings_table = 'CREATE TABLE groupings_data (
	name VARCHAR NOT NULL,
	notes VARCHAR DEFAULT \'\' NOT NULL,
	cover_id VARCHAR DEFAULT \'\' NOT NULL,
	loved BOOLEAN DEFAULT FALSE NOT NULL,
	${timestamps}
	PRIMARY KEY (name)
)'

// file_id_len is the length of an ID. As 8 hex digits (the same as the first part of
// a UUID) there are 4 billion of them, and new_id never returns one twice.
const file_id_len = 8

// The first hex digit of an ID is what it is the ID of, so that an ID on its own
// says where to look for it. The rest of it is random (or, for a cover, from
// the image).
const mix_id_prefix = '1'
const tracklist_id_prefix = '2'
const track_id_prefix = '3'
const cover_id_prefix = '4'
const view_id_prefix = '5'

// new_id returns a random ID that starts with prefix and isn't in ids, and adds
// it to ids. The ID of something never changes, so it can be used to refer to
// it later.
fn new_id(prefix string, mut ids map[string]bool) string {
	for {
		id := prefix + rand.hex(file_id_len - prefix.len)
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
	for row in db.query("SELECT id FROM mixes_data WHERE id <> ''")! {
		ids[row.get_string('ID')!] = true
	}

	return ids
}

// table_names returns the names in a table such as the artists, in lower case.
fn table_names(mut db vsql.Connection, table string) !map[string]bool {
	mut names := map[string]bool{}
	for row in db.query('SELECT name FROM ${data_table(table)}')! {
		names[row.get_string('NAME')!.to_lower()] = true
	}

	return names
}

// add_name adds an artist, a grouping, a genre or a label to its table if it's not in names (see
// table_names) already. The case is ignored, so the first way that a name is
// written is kept. There is no artist or label without a name, but there is
// such a grouping and such a genre.
fn add_name(mut db vsql.Connection, table string, mut names map[string]bool, name string) ! {
	if (name == '' && table !in ['groupings', 'genres']) || name.to_lower() in names {
		return
	}

	mut insert := db.prepare('INSERT INTO ${data_table(table)} (name, loved) VALUES (?, ?)')!
	insert.query({
		'?1': vsql.new_varchar_value(name)
		'?2': vsql.new_boolean_value(false)
	})!
	names[name.to_lower()] = true
}

// set_grouping_covers gives a cover to each grouping that doesn't have one,
// which is the cover of the first of its files (in the order of their paths)
// that has one. The cover of a grouping is never changed after that. The files
// that have no grouping are not a grouping that has a cover.
fn set_grouping_covers(mut db vsql.Connection) ! {
	mut without := []string{}
	for row in db.query("SELECT name FROM groupings_data WHERE cover_id = ''")! {
		name := row.get_string('NAME')!
		if name != '' {
			without << name
		}
	}
	if without.len == 0 {
		return
	}

	mut first := map[string]string{}
	for row in db.query('SELECT "GROUPING", cover_id FROM mixes_data
		WHERE "GROUPING" <> \'\' AND cover_id <> \'\' ORDER BY path')! {
		grouping := row.get_string('GROUPING')!.to_lower()
		if grouping !in first {
			first[grouping] = row.get_string('COVER_ID')!
		}
	}

	mut update := db.prepare('UPDATE groupings_data SET cover_id = ?, ${modified} WHERE name = ?')!
	for name in without {
		cover := first[name.to_lower()] or { continue }
		update.query({
			'?1': vsql.new_varchar_value(cover)
			'?2': vsql.new_varchar_value(name)
		})!
	}
}

// track_key is what makes a track the same as another one.
fn track_key(artist string, title string, version string) string {
	return '${artist.to_lower()}\x01${title.to_lower()}\x01${version.to_lower()}'
}

// track_ids returns the ID of every track by its key (see track_key).
fn track_ids(mut db vsql.Connection) !map[string]string {
	mut ids := map[string]string{}
	for row in db.query('SELECT id, artist, title, version FROM tracks_data')! {
		artist := row.get('ARTIST')!
		title := row.get('TITLE')!
		version := row.get('VERSION')!
		key := track_key(text_of(artist), text_of(title), text_of(version))
		ids[key] = row.get_string('ID')!
	}

	return ids
}

// used_ids returns the IDs of track_ids. It's made once, rather than for each
// track that is added, as a library has many thousands of tracks.
fn used_ids(ids map[string]string) map[string]bool {
	mut used := map[string]bool{}
	for _, id in ids {
		used[id] = true
	}

	return used
}

// add_track returns the ID of a track, which is added if it's not in known (see
// track_ids) already. The first way that the artist, title and version were
// written is kept. used is the IDs of known (see used_ids), which the ID of an
// added track is added to.
fn add_track(mut db vsql.Connection, mut known map[string]string, mut used map[string]bool, name TrackName) !string {
	key := track_key(name.artist, name.title, name.version)
	if key in known {
		return known[key]
	}

	id := new_id(track_id_prefix, mut used)
	mut insert := db.prepare('INSERT INTO tracks_data (id, artist, title, version, loved) VALUES (?, ?, ?, ?, ?)')!
	insert.query({
		'?1': vsql.new_varchar_value(id)
		'?2': vsql.new_varchar_value(name.artist)
		'?3': vsql.new_varchar_value(name.title)
		'?4': vsql.new_varchar_value(name.version)
		'?5': vsql.new_boolean_value(false)
	})!
	known[key] = id

	return id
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

// check_db is an error for what isn't a database of turnip, and for one that
// was made by a newer turnip. A database that was made by an older one has the
// migrations that it hasn't had.
fn check_db(mut db vsql.Connection) ! {
	// This is on every open, so it has to be quick. Looking at the columns in
	// information_schema is not.
	db_version(mut db) or {
		return error('is not a database of turnip, create a new one with: turnip init')
	}
	migrate(mut db)!
}

// db_version is how many migrations a database has had.
fn db_version(mut db vsql.Connection) !int {
	for row in db.query('SELECT version FROM turnip')! {
		return row.get_int('VERSION')!
	}

	return error('there is no version')
}

// migrate gives a database each migration that it hasn't had, in its order,
// and the views of the kinds as this turnip has them (see make_views).
// Each one is done together with the version that it makes it, or not at all.
// The fields table is written again after any of them, as it's what the kinds
// are (see write_fields).
fn migrate(mut db vsql.Connection) ! {
	version := db_version(mut db)!
	all := migrations()
	if version > all.len {
		return error('was made by a newer version of turnip (it has had ${version} migrations, and this one has ${all.len})')
	}
	for i in version .. all.len {
		db.query('START TRANSACTION')!
		all[i](mut db) or {
			db.query('ROLLBACK')!
			return error('migration ${i + 1}: ${err.msg()}')
		}
		db.query('UPDATE turnip SET version = ${i + 1}')!
		db.query('COMMIT')!
	}
	// The fields table is what the kinds are (see write_fields), as the views
	// are.
	if make_views(mut db, version > 0)! || version < all.len {
		write_fields(mut db)!
	}
}

// views_hash is what the views of the kinds are (see kind_views), as a hash.
fn views_hash() string {
	return sha256.hexhash(kind_views().join('\n'))
}

// make_views makes the views of the kinds (see kind_views) when they aren't
// what the database has (see views_hash): the ones that there are are dropped
// first. A database that has views without a hash of them (had_views, such as
// one whose views were made by hand) has them dropped too. They are counted again after (see count_view_rows).
fn make_views(mut db vsql.Connection, had_views bool) !bool {
	hash := views_hash()
	mut exist := had_views
	for row in db.query('SELECT hash FROM turnip_views')! {
		if row.get_string('HASH')! == hash {
			return false
		}
		exist = true
	}
	db.query('START TRANSACTION')!
	make_views_now(mut db, exist, hash) or {
		db.query('ROLLBACK')!
		return error('views: ${err.msg()}')
	}
	db.query('COMMIT')!
	count_view_rows(mut db)!
	return true
}

fn make_views_now(mut db vsql.Connection, exist bool, hash string) ! {
	if exist {
		for kind in kinds {
			db.query('DROP VIEW ${kind.name}')!
		}
	}
	for stmt in kind_views() {
		db.query(stmt)!
	}
	db.query('DELETE FROM turnip_views')!
	db.query('INSERT INTO turnip_views (hash) VALUES (${sql_text(hash)})')!
}

// count_view_rows sets how many rows each view of the app has (see
// View.row_count) to what its query has now. A view whose query doesn't run
// has none.
fn count_view_rows(mut db vsql.Connection) ! {
	for view in read_views(mut db)! {
		kind := kind_of(view.kind) or { continue }
		// A view of all of its rows is counted from the tables, which is much
		// faster than running it, as that works out every field of every row.
		if view_is_all_rows(view.query) {
			if count := kind_row_count(mut db, kind.name) {
				write_row_count(mut db, view.id, count)!
				continue
			}
		}
		rows := db.query(quote_names(kind.view_query(view.query))) or {
			db.query('UPDATE views SET row_count = NULL WHERE id = ${sql_text(view.id)}')!
			continue
		}
		mut n := 0
		for _ in rows {
			n++
		}
		write_row_count(mut db, view.id, n)!
	}
}

// view_is_all_rows is if the query of a view has every row of its kind: it's
// nothing, or only an ORDER BY.
fn view_is_all_rows(query string) bool {
	text := query.trim_space()
	return text == '' || (starts_with_word(text, ['order']) && !text.to_lower().contains('limit')
		&& !text.to_lower().contains('offset') && !text.to_lower().contains('fetch'))
}

// kind_row_counts are how to count the rows of each view of kind_views without
// working out its fields: the FROM of the view, without what is joined to it
// with LEFT JOIN (which doesn't change how many rows there are).
const kind_row_counts = {
	'mixes':      'SELECT COUNT(*) AS n FROM mixes_data m'
	'tracklists': 'SELECT COUNT(*) AS n FROM tracklists_data x JOIN tracks_data t ON t.id = x.track_id'
	'tracks':     'SELECT COUNT(*) AS n FROM tracks_data t'
	'artists':    'SELECT COUNT(*) AS n FROM artists_data a'
	'labels':     'SELECT COUNT(*) AS n FROM labels_data a'
	'genres':     'SELECT COUNT(*) AS n FROM genres_data g'
	'groupings':  'SELECT COUNT(*) AS n FROM groupings_data g'
}

// kind_row_count is how many rows the view of a kind has, or none for a kind
// that isn't in kind_row_counts.
fn kind_row_count(mut db vsql.Connection, kind string) ?int {
	query := kind_row_counts[kind] or { return none }
	rows := db.query(query) or { return none }
	for row in rows {
		return int(row.get('N') or { return none }.int_value())
	}
	return none
}

// prefixed_times are the added_time and the modified_time of a view (see
// local_times) with a prefix.
fn prefixed_times(prefix string, alias string) string {
	return '${local_time('${alias}.added_time')} AS ${prefix}added_time, ${local_time('${alias}.modified_time')} AS ${prefix}modified_time'
}

// aliased are columns of a table (by its alias) with a prefix, such as
// "m.title AS mix_title". GROUPING and DATE are words of SQL, so they are
// quoted (see quoted_name).
fn aliased(alias string, prefix string, columns []string) string {
	return columns.map('${alias}.${quoted_name(it)} AS ${prefix}${it}').join(', ')
}

// or_empty are columns of a table (by its alias) with a prefix, as aliased, but
// each that has no value is '' instead, which is for a table that's joined
// with LEFT JOIN.
fn or_empty(alias string, prefix string, columns []string) string {
	return columns.map("COALESCE(${alias}.${quoted_name(it)}, '') AS ${prefix}${it}").join(', ')
}

// urls_or_empty are url_count and urls of a view (see prefixed_urls), with no
// addresses as empty.
fn urls_or_empty(prefix string, table string, column string, value string) string {
	return "(SELECT COUNT(*) FROM ${table} u WHERE u.${column} = ${value}) AS ${prefix}url_count,
	COALESCE((
		SELECT LISTAGG(u.url, '\n') WITHIN GROUP (ORDER BY u.url)
		FROM ${table} u WHERE u.${column} = ${value}
	), '') AS ${prefix}urls"
}

// kind_views are the views of the kinds (see data_table), where each column
// that is calculated is a subquery of its own, and each field starts with what
// it is of (see Kind.prefix): a field of a kind with what one of it is, such as
// mix_title, and a field of a row of a tracklist with tracklist_, or with what
// it is of when that's its track or its mix (such as track_title and
// mix_title). A mix also has mix_display_name, which is its name, or else its
// title, or else where its file is. No column of them is NULL, as no column of the tables is (see
// schema): what is calculated, such as the date that a mix was last listened
// to, is '' (or 0) without a value too. A mix without a cue sheet has a mix_track_count of 0,
// and the dates of a grouping are of the mixes that have one.
fn kind_views() []string {
	return [
		"CREATE VIEW mixes AS SELECT ${aliased('m', 'mix_', ['path', 'id', 'title'])},
	m.name AS mix_name,
	CASE WHEN m.name <> '' THEN m.name WHEN m.title <> '' THEN m.title ELSE m.path END AS mix_display_name,
	${aliased('m', 'mix_', ['artist', 'album', 'album_artist', 'composer', 'genre', 'grouping',
		'date', 'track_number', 'track_total', 'disc_number', 'disc_total', 'comment', 'format',
		'duration', 'bit_rate', 'sample_rate', 'channels', 'size', 'audio_modified_time', 'cue_path', 'cue_modified_time',
		'new_path'])},
	CASE
		WHEN SUBSTRING(m.\"DATE\" FROM 1 FOR 4) BETWEEN '0000' AND '9999' THEN SUBSTRING(m.\"DATE\" FROM 1 FOR 4)
		ELSE ''
	END AS mix_year,
	(SELECT COUNT(*) FROM tracklists_data x WHERE x.mix_path = m.path) AS mix_track_count,
	m.cover_id AS mix_cover,
	${aliased('m', 'mix_', ['cover_format', 'cover_size', 'cover_width', 'cover_height'])},
	COALESCE((
		SELECT SUBSTRING(CAST(CAST(MAX(l.listened_time) AT LOCAL AS DATE) AS VARCHAR(20)) FROM 7 FOR 10)
		FROM listened l WHERE l.path = m.path
	), '') AS mix_listened_time,
	(SELECT COUNT(*) FROM listened l WHERE l.path = m.path) AS mix_listened_count,
	EXISTS (SELECT 1 FROM listened l WHERE l.path = m.path) AS mix_listened,
	${aliased('m', 'mix_', ['loved', 'episode', 'location', 'tracklist'])},
	${urls_or_empty('mix_', 'mix_urls', 'mix_id', 'm.id')},
	${prefixed_times('mix_', 'm')}
FROM mixes_data m",
		"CREATE VIEW tracklists AS SELECT
	COALESCE('${tracklist_id_prefix}' || SUBSTRING(m.id FROM 2) || '-' || CAST(x.track_number AS VARCHAR(10)), '') AS tracklist_id,
	${aliased('x', 'tracklist_', ['track_number', 'start_time', 'duration', 'notes', 'estimated',
		'loved'])},
	${prefixed_times('tracklist_', 'x')},
	x.track_id, ${aliased('t', 'track_', ['artist', 'title', 'version'])},
	${urls_or_empty('track_', 'track_urls', 'track_id', 'x.track_id')},
	COALESCE(m.id, '') AS mix_id, x.mix_path,
	CASE
		WHEN COALESCE(m.name, '') <> '' THEN m.name
		WHEN COALESCE(m.title, '') <> '' THEN m.title
		ELSE x.mix_path
	END AS mix_display_name,
	${or_empty('m', 'mix_', ['name', 'title', 'artist', 'grouping', 'date', 'genre'])},
	COALESCE(m.cover_id, '') AS mix_cover
FROM tracklists_data x
JOIN tracks_data t ON t.id = x.track_id
LEFT JOIN mixes_data m ON m.path = x.mix_path",
		"CREATE VIEW tracks AS SELECT ${aliased('t', 'track_', ['id', 'artist', 'title', 'version'])},
	(SELECT COUNT(DISTINCT x.mix_path) FROM tracklists_data x WHERE x.track_id = t.id) AS track_tracklist_count,
	COALESCE((
		SELECT LISTAGG(l.label, '${label_separator}') WITHIN GROUP (ORDER BY l.label)
		FROM track_labels l WHERE l.track_id = t.id
	), '') AS track_labels,
	t.loved AS track_loved,
	${urls_or_empty('track_', 'track_urls', 'track_id', 't.id')},
	${prefixed_times('track_', 't')}
FROM tracks_data t",
		'CREATE VIEW artists AS SELECT a.name AS artist_name,
	(SELECT COUNT(*) FROM mixes_data m WHERE m.artist_key = LOWER(a.name)) + (
		SELECT COUNT(*) FROM mixes_data m
		WHERE m.album_artist_key = LOWER(a.name) AND m.artist_key <> LOWER(a.name)
	) AS artist_mix_count,
	(SELECT COUNT(*) FROM tracks_data t WHERE t.artist_key = LOWER(a.name)) AS artist_track_count,
	a.notes AS artist_notes, a.loved AS artist_loved,
	${urls_or_empty('artist_', 'artist_urls', 'artist_key', 'LOWER(a.name)')},
	${prefixed_times('artist_', 'a')}
FROM artists_data a',
		'CREATE VIEW labels AS SELECT a.name AS label_name,
	(SELECT COUNT(*) FROM track_labels l WHERE l.label_key = LOWER(a.name)) AS label_track_count,
	a.notes AS label_notes, a.loved AS label_loved,
	${urls_or_empty('label_', 'label_urls', 'label_key', 'LOWER(a.name)')},
	${prefixed_times('label_', 'a')}
FROM labels_data a',
		'CREATE VIEW genres AS SELECT g.name AS genre_name,
	(SELECT COUNT(*) FROM mixes_data m WHERE m.genre_key = LOWER(g.name)) AS genre_mix_count,
	(
		SELECT COUNT(*) FROM mixes_data m
		WHERE m.genre_key = LOWER(g.name) AND EXISTS (SELECT 1 FROM listened l WHERE l.path = m.path)
	) AS genre_listened_count,
	(SELECT COALESCE(SUM(m.size), 0) FROM mixes_data m WHERE m.genre_key = LOWER(g.name)) AS genre_size,
	g.loved AS genre_loved,
	${urls_or_empty('genre_', 'genre_urls', 'genre_key', 'LOWER(g.name)')},
	${prefixed_times('genre_', 'g')}
FROM genres_data g',
		"CREATE VIEW groupings AS SELECT g.name AS grouping_name,
	COALESCE((
		SELECT MIN(m.\"DATE\") FROM mixes_data m
		WHERE m.grouping_key = LOWER(g.name) AND m.\"DATE\" <> ''
	), '') AS grouping_earliest_date,
	COALESCE((
		SELECT MAX(m.\"DATE\") FROM mixes_data m
		WHERE m.grouping_key = LOWER(g.name) AND m.\"DATE\" <> ''
	), '') AS grouping_latest_date,
	(SELECT COUNT(*) FROM mixes_data m WHERE m.grouping_key = LOWER(g.name)) AS grouping_mix_count,
	(
		SELECT COUNT(*) FROM mixes_data m
		WHERE m.grouping_key = LOWER(g.name) AND EXISTS (SELECT 1 FROM listened l WHERE l.path = m.path)
	) AS grouping_listened_count,
	(
		SELECT COUNT(DISTINCT x.track_id)
		FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path
		WHERE m.grouping_key = LOWER(g.name)
	) AS grouping_track_count,
	(SELECT COALESCE(SUM(m.size), 0) FROM mixes_data m WHERE m.grouping_key = LOWER(g.name)) AS grouping_size,
	g.notes AS grouping_notes, g.cover_id AS grouping_cover_id, g.loved AS grouping_loved,
	${urls_or_empty('grouping_', 'grouping_urls', 'grouping_key', 'LOWER(g.name)')},
	${prefixed_times('grouping_', 'g')}
FROM groupings_data g",
	]
}
