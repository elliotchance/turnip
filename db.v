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
fn migrations() []fn (mut Db) ! {
	return [migration_1, migration_2, migration_3, migration_4, migration_5, migration_6, migration_7,
		migration_8, migration_9, migration_10, migration_11]
}

// migration_1 makes every table, and the default views of the app.
fn migration_1(mut db Db) ! {
	for stmt in schema {
		db.query(stmt)!
	}
	for name, _ in url_tables {
		db.query(url_table(name))!
	}
	make_indexes(mut db)!
	db.query(turnip_views_table)!
	add_default_views(mut db)!
}

// migration_2 takes away the tracklists as a kind: a tracklist is only what
// links the mixes and the tracks now. Its view is dropped, the tabs of it and
// its default query are removed (another tab is the main one if it was), and
// track_tracklist_count is track_mix_count in the queries of the tabs and the
// default queries. A track is no longer loved in a mix of its own, only as a
// track, so that column of tracklists_data is dropped.
fn migration_2(mut db Db) ! {
	for _ in db.query("SELECT table_name FROM information_schema.views WHERE table_schema = 'PUBLIC' AND table_name = 'TRACKLISTS'")! {
		db.query('DROP VIEW tracklists')!
	}
	db.query("DELETE FROM views WHERE kind = 'tracklists'")!
	mut has_main := false
	mut first := ''
	for row in db.query('SELECT id, is_main FROM views ORDER BY tab_order')! {
		if first == '' {
			first = row.get_string('ID')!
		}
		if is_loved(row.get('IS_MAIN')!) {
			has_main = true
		}
	}
	if !has_main && first != '' {
		write_main_view(mut db, first)!
	}
	db.query("DELETE FROM settings WHERE name = 'default_query_tracklists'")!
	db.query("UPDATE views SET query = REPLACE(query, 'track_tracklist_count', 'track_mix_count')")!
	db.query("UPDATE settings SET setting = REPLACE(setting, 'track_tracklist_count', 'track_mix_count') WHERE name LIKE 'default_query_%'")!
	db.query('ALTER TABLE tracklists_data DROP COLUMN loved')!
}

// migration_3 writes the text of every tracklist again, as its track numbers
// have zeros in front of them now (see format_tracklist).
fn migration_3(mut db Db) ! {
	set_tracklist_texts(mut db, none)!
}

// migration_4 writes the text of every tracklist again, as a time that was
// estimated is in it now, as [~H:MM:SS] (see format_track_start).
fn migration_4(mut db Db) ! {
	set_tracklist_texts(mut db, none)!
}

// migration_5 writes the text of every tracklist again, as a time that is
// known has a space before it when any are estimated, to line up (see
// format_track_start).
fn migration_5(mut db Db) ! {
	set_tracklist_texts(mut db, none)!
}

// migration_6 gives a label a parent (see split_label_parent), and makes the
// labels that were written with one, such as "COLORIZE (ENHANCED)", the label
// without it ("COLORIZE") that has the parent ("ENHANCED").
fn migration_6(mut db Db) ! {
	db.query("ALTER TABLE labels_data ADD COLUMN parent VARCHAR DEFAULT '' NOT NULL")!
	split_label_parents(mut db)!
}

// migration_7 renames the fields of the audio file of a mix to start with
// file_ (such as mix_title to file_title), which leaves mix_ for what is about
// the mix itself (see file_fields). What a database keeps that has them is
// written again with the new names: the queries of the tabs, the default
// queries, the file name (where files are organized to) and the settings that
// set a field from a tracklist.
fn migration_7(mut db Db) ! {
	mut renamed := map[string]string{}
	for row in db.query('SELECT id, query FROM views')! {
		renamed[row.get_string('ID')!] = rename_file_fields(row.get_string('QUERY')!)
	}
	mut rewrite := db.prepare('UPDATE views SET query = ? WHERE id = ?')!
	for id, query in renamed {
		rewrite.query({
			'?1': vsql.new_varchar_value(query)
			'?2': vsql.new_varchar_value(id)
		})!
	}
	mut settings := map[string]string{}
	for row in db.query('SELECT name, setting FROM settings')! {
		settings[row.get_string('NAME')!] = row.get_string('SETTING')!
	}
	mut update := db.prepare('UPDATE settings SET name = ?, setting = ? WHERE name = ?')!
	for name, value in settings {
		mut new_name := name
		mut new_value := value
		if name == 'file_name' || name.starts_with('default_query_') {
			new_value = rename_file_fields(value)
		} else if name.starts_with(tracklists_prefix) {
			// 1001tracklists_title, and 1001tracklists_title_enabled.
			field := name.trim_string_left(tracklists_prefix).trim_string_right(enabled_suffix)
			if field in file_fields {
				new_name = tracklists_prefix + file_prefix + name.trim_string_left(tracklists_prefix)
			}
		}
		if new_name != name || new_value != value {
			update.query({
				'?1': vsql.new_varchar_value(new_name)
				'?2': vsql.new_varchar_value(new_value)
				'?3': vsql.new_varchar_value(name)
			})!
		}
	}
}

// migration_11 writes the text of every tracklist again, as its times are
// H:MM:SS now, without a zero in front of the hours (see format_hms).
fn migration_11(mut db Db) ! {
	set_tracklist_texts(mut db, none)!
}

// migration_9 writes the genres of a mix (see migration_8) with commas between
// them, as they are meant to be (see genre_separator), instead of on lines of
// their own, which look like they are squashed together where they are shown.
fn migration_9(mut db Db) ! {
	db.query("UPDATE mixes_data SET mix_genre = REPLACE(REPLACE(mix_genre, CHR(13), ''), CHR(10), ', ') WHERE mix_genre LIKE '%' || CHR(10) || '%'")!
}

// migration_10 keeps the page of the tracklist of a mix (see mix_page_cache)
// compressed with gzip (see keep_tracklist_page), as page_gzip, in place of
// its text, which is many times bigger. A mix without one has NULL. The views
// of the kinds have the column, so they are dropped first, and made again with
// it decompressed (see make_views).
fn migration_10(mut db Db) ! {
	drop_kind_views(mut db)!
	db.query('DELETE FROM turnip_views')!
	db.query('ALTER TABLE mixes_data ADD COLUMN page_gzip VARBINARY(10485760)')!
	db.query("UPDATE mixes_data SET page_gzip = COMPRESS(TEXT_TO_BINARY(page_cache)) WHERE page_cache <> ''")!
	db.query('ALTER TABLE mixes_data DROP COLUMN page_cache')!
}

// migration_8 gives a mix the fields of its own: what it was imported as, which
// its file doesn't have to say (see mix_columns). They start as what the tags of
// the file have (a genre such as "Mixes/Colorcast" is not one), and are what an
// import sets from then on. The name of a mix is its title now, and what is
// imported has the names that the site has (see import_renames).
fn migration_8(mut db Db) ! {
	db.query("ALTER TABLE mixes_data ADD COLUMN mix_full_title VARCHAR DEFAULT '' NOT NULL")!
	db.query("ALTER TABLE mixes_data ADD COLUMN mix_artist VARCHAR DEFAULT '' NOT NULL")!
	db.query("ALTER TABLE mixes_data ADD COLUMN mix_date VARCHAR DEFAULT '' NOT NULL")!
	db.query("ALTER TABLE mixes_data ADD COLUMN mix_genre VARCHAR DEFAULT '' NOT NULL")!
	db.query("ALTER TABLE mixes_data ADD COLUMN mix_source VARCHAR DEFAULT '' NOT NULL")!
	db.query('ALTER TABLE mixes_data ADD COLUMN mix_duration DOUBLE PRECISION DEFAULT 0 NOT NULL')!
	db.query('UPDATE mixes_data SET mix_artist = artist, mix_date = "DATE", mix_source = "GROUPING", mix_duration = duration, mix_genre = CASE WHEN genre LIKE \'Mixes/%\' THEN \'\' ELSE genre END')!
	mut queries := map[string]string{}
	for row in db.query('SELECT id, query FROM views')! {
		queries[row.get_string('ID')!] = rename_words(row.get_string('QUERY')!, {
			'mix_name': 'mix_title'
		})
	}
	mut rewrite := db.prepare('UPDATE views SET query = ? WHERE id = ?')!
	for id, query in queries {
		rewrite.query({
			'?1': vsql.new_varchar_value(query)
			'?2': vsql.new_varchar_value(id)
		})!
	}
	mut settings := map[string]string{}
	for row in db.query('SELECT name, setting FROM settings')! {
		settings[row.get_string('NAME')!] = row.get_string('SETTING')!
	}
	mut update := db.prepare('UPDATE settings SET name = ?, setting = ? WHERE name = ?')!
	for name, value in settings {
		mut new_name := name
		mut new_value := value
		if name == 'file_name' || name.starts_with('default_query_') {
			new_value = rename_words(value, {
				'mix_name': 'mix_title'
			})
		} else if name.starts_with(tracklists_prefix) && name != source_aliases_setting {
			new_value = rename_words(value, import_renames)
			// The setting of the name of a mix is of its title.
			if name == tracklists_prefix + 'name' {
				new_name = tracklists_prefix + 'title'
			} else if name == tracklists_prefix + 'name' + enabled_suffix {
				new_name = tracklists_prefix + 'title' + enabled_suffix
			}
		}
		if new_name != name || new_value != value {
			update.query({
				'?1': vsql.new_varchar_value(new_name)
				'?2': vsql.new_varchar_value(new_value)
				'?3': vsql.new_varchar_value(name)
			})!
		}
	}
}

// import_renames are the variables of what is imported that have another name
// (see migration_8): the whole title is import_full_title, the name is the title,
// and the rest are as the site says.
const import_renames = {
	'import_title':      'import_full_title'
	'import_name':       'import_title'
	'import_grouping':   'import_source'
	'import_short_link': 'import_short_url'
	'import_artwork':    'import_cover'
}

// rename_words is text with each word that is a key of renames (a whole name,
// not the start of a longer one) as what it is renamed to.
fn rename_words(text string, renames map[string]string) string {
	mut out := []u8{cap: text.len}
	mut i := 0
	for i < text.len {
		if is_word_byte(text[i]) && (i == 0 || !is_word_byte(text[i - 1])) {
			mut end := i
			for end < text.len && is_word_byte(text[end]) {
				end++
			}
			word := text[i..end]
			out << (renames[word] or { word }).bytes()
			i = end
			continue
		}
		out << text[i]
		i++
	}

	return out.bytestr()
}

// file_fields are the fields of a mix (without mix_) that are of its audio
// file, which start with file_ instead (see migration_7).
const file_fields = ['path', 'format', 'bit_rate', 'sample_rate', 'channels', 'size',
	'audio_modified_time', 'cue_modified_time', 'cue_path', 'cover', 'cover_format', 'cover_size',
	'cover_width', 'cover_height', 'title', 'artist', 'album_artist', 'album', 'composer', 'genre',
	'grouping', 'date', 'track_number', 'track_total', 'disc_number', 'disc_total', 'comment',
	'duration']

// rename_file_fields is text with each field of a mix that is of its audio file
// (see file_fields) as mix_ and its name, with file_ and its name instead.
// Something that only starts as one (such as mix_genres) is not one.
fn rename_file_fields(text string) string {
	mut out := []u8{cap: text.len}
	mut i := 0
	for i < text.len {
		if text[i..].starts_with('mix_') && (i == 0 || !is_word_byte(text[i - 1])) {
			mut end := i + 4
			for end < text.len && is_word_byte(text[end]) {
				end++
			}
			if text[i + 4..end] in file_fields {
				out << file_prefix.bytes()
				out << text[i + 4..end].bytes()
				i = end
				continue
			}
		}
		out << text[i]
		i++
	}

	return out.bytestr()
}

// is_word_byte is if a byte is part of a name: a letter, a digit or an
// underscore.
fn is_word_byte(b u8) bool {
	return b.is_letter() || b.is_digit() || b == `_`
}

// split_label_parents changes each label that is written with a parent (see
// split_label_parent) to the label without it, which has the parent. The
// label that it becomes keeps what it has already (its notes, love and
// addresses are joined with those of the label that was written with a parent),
// and each track that had the label has the other one.
fn split_label_parents(mut db Db) ! {
	mut written := [][]string{}
	for row in db.query('SELECT name FROM labels_data')! {
		name := row.get_string('NAME')!
		label, parent := split_label_parent(name)
		if label != '' && label != name {
			written << [name, label, parent]
		}
	}
	for one in written {
		name, label, parent := one[0], one[1], one[2]
		key := label.to_lower()
		mut find := db.prepare('SELECT name, notes, loved FROM labels_data WHERE LOWER(name) = ?')!
		mut other_name := ''
		mut other_notes := ''
		mut other_loved := false
		for row in find.query({
			'?1': vsql.new_varchar_value(key)
		})! {
			other_name = row.get_string('NAME')!
			other_notes = row.get_string('NOTES')!
			other_loved = is_loved(row.get('LOVED')!)
		}
		mut data := db.prepare('SELECT notes, loved FROM labels_data WHERE name = ?')!
		mut notes := ''
		mut loved := false
		for row in data.query({
			'?1': vsql.new_varchar_value(name)
		})! {
			notes = row.get_string('NOTES')!
			loved = is_loved(row.get('LOVED')!)
		}
		if other_name == '' {
			mut relabel := db.prepare('UPDATE labels_data SET name = ?, parent = ? WHERE name = ?')!
			relabel.query({
				'?1': vsql.new_varchar_value(label)
				'?2': vsql.new_varchar_value(parent)
				'?3': vsql.new_varchar_value(name)
			})!
		} else {
			mut join := db.prepare('UPDATE labels_data SET notes = ?, loved = ? WHERE name = ?')!
			join.query({
				'?1': vsql.new_varchar_value(if other_notes.trim_space() == '' {
					notes
				} else {
					other_notes
				})
				'?2': vsql.new_boolean_value(other_loved || loved)
				'?3': vsql.new_varchar_value(other_name)
			})!
			mut give := db.prepare("UPDATE labels_data SET parent = ? WHERE name = ? AND parent = ''")!
			give.query({
				'?1': vsql.new_varchar_value(parent)
				'?2': vsql.new_varchar_value(other_name)
			})!
			mut remove := db.prepare('DELETE FROM labels_data WHERE name = ?')!
			remove.query({
				'?1': vsql.new_varchar_value(name)
			})!
		}
		mut tracks := db.prepare('SELECT track_id FROM track_labels WHERE label_key = ?')!
		mut ids := []string{}
		for row in tracks.query({
			'?1': vsql.new_varchar_value(name.to_lower())
		})! {
			ids << row.get_string('TRACK_ID')!
		}
		mut has := db.prepare('SELECT track_id FROM track_labels WHERE track_id = ? AND label_key = ?')!
		mut insert := db.prepare('INSERT INTO track_labels (track_id, label) VALUES (?, ?)')!
		for id in ids {
			mut already := false
			for _ in has.query({
				'?1': vsql.new_varchar_value(id)
				'?2': vsql.new_varchar_value(key)
			})! {
				already = true
			}
			if !already {
				insert.query({
					'?1': vsql.new_varchar_value(id)
					'?2': vsql.new_varchar_value(if other_name == '' { label } else { other_name })
				})!
			}
		}
		mut delete := db.prepare('DELETE FROM track_labels WHERE label_key = ?')!
		delete.query({
			'?1': vsql.new_varchar_value(name.to_lower())
		})!
		// An address of the label that was written with a parent is of the
		// label, unless it has it.
		mut urls := db.prepare('SELECT url FROM label_urls WHERE label_key = ?')!
		mut moved := []string{}
		for row in urls.query({
			'?1': vsql.new_varchar_value(name.to_lower())
		})! {
			moved << row.get_string('URL')!
		}
		mut has_url := db.prepare('SELECT url FROM label_urls WHERE label_key = ? AND url = ?')!
		mut add_url := db.prepare('INSERT INTO label_urls (label, url) VALUES (?, ?)')!
		for url in moved {
			mut exists := false
			for _ in has_url.query({
				'?1': vsql.new_varchar_value(key)
				'?2': vsql.new_varchar_value(url)
			})! {
				exists = true
			}
			if !exists {
				add_url.query({
					'?1': vsql.new_varchar_value(if other_name == '' { label } else { other_name })
					'?2': vsql.new_varchar_value(url)
				})!
			}
		}
		mut delete_urls := db.prepare('DELETE FROM label_urls WHERE label_key = ?')!
		delete_urls.query({
			'?1': vsql.new_varchar_value(name.to_lower())
		})!
	}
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

// mix_genres_table has the genres of each mix, which is a set: a mix has a
// genre once, whatever its case. It's what the genre of the mix (in
// mixes_data, see genre_separator) is split into, which set_mix_genres keeps
// it as. A mix without a genre has the genre with an empty name, as that is a
// genre of its own (see genres_table).
const mix_genres_table = 'CREATE TABLE mix_genres (
	mix_path VARCHAR NOT NULL,
	genre VARCHAR NOT NULL,
	genre_key VARCHAR GENERATED ALWAYS AS (${name_key('genre')}),
	PRIMARY KEY (mix_path, genre)
)'

// genre_separator is between the genres of a mix where they are written
// together, such as in the genre of a mix ("Trance, Progressive House"), as
// 1001Tracklists does. A tag that has several values has each genre as one of
// them instead (see split_genres).
const genre_separator = ', '

// split_genres are the genres that are written together: separated by commas
// (see genre_separator) or on lines of their own, without the empty ones and
// the ones that are there before (whatever their case).
fn split_genres(text string) []string {
	mut genres := []string{}
	mut seen := map[string]bool{}
	for line in text.split_into_lines() {
		for part in line.split(',') {
			genre := part.trim_space()
			if genre == '' || genre.to_lower() in seen {
				continue
			}
			seen[genre.to_lower()] = true
			genres << genre
		}
	}

	return genres
}

// join_genres is genres as the genre of a mix (see genre_separator).
fn join_genres(genres []string) string {
	return split_genres(genres.join('\n')).join(genre_separator)
}

// label_separator is between the labels of a track where they are written
// together, such as "DRUMCODE / ARMADA", as 1001Tracklists does.
const label_separator = ' / '

// split_labels are the labels that are written together (see
// label_separator), such as in the square brackets of a tracklist.
fn split_labels(text string) []string {
	return text.split(label_separator).map(it.trim_space()).filter(it != '')
}

// split_label_parent is a label that is written with the label that it's of
// (its parent) in brackets after it, such as "COLORIZE (ENHANCED)", as the
// label ("COLORIZE") and the parent ("ENHANCED"). A label that isn't written
// that way is as it is, with no parent.
//
// Text that was read in the wrong encoding has a U+FFFD where it had a no-break
// space, which is a space before the parent and nothing at the end, such as
// "ARMIND\uFFFD" and "ASOT\uFFFD(ARMADA" (which lost its end as well).
fn split_label_parent(written string) (string, string) {
	mut text := written.trim_space()
	for text.ends_with(unreadable) {
		text = text[..text.len - unreadable.len].trim_space()
	}
	if text.contains(unreadable + '(') {
		text = text.replace(unreadable + '(', ' (')
		if !text.ends_with(')') {
			text += ')'
		}
	}
	if !text.ends_with(')') {
		return text, ''
	}
	open := text.last_index('(') or { return text, '' }
	label := text[..open].trim_space()
	parent := text[open + 1..text.len - 1].trim_space()
	if label == '' || parent == '' || parent.contains('(') || parent.contains(')') {
		return text, ''
	}

	return label, parent
}

// label_without_parent is a label that is written with a parent (see
// split_label_parent), without it.
fn label_without_parent(written string) string {
	label, _ := split_label_parent(written)

	return label
}

// unreadable is U+FFFD, which is what a character that can't be read becomes.
const unreadable = '\uFFFD'

// clean_labels are the labels of a track (written together, see split_labels)
// without their parents, once each, which is how they are in a tracklist and a
// cue sheet.
fn clean_labels(text string) string {
	mut labels := []string{}
	mut keys := map[string]bool{}
	for one in split_labels(text) {
		label := label_without_parent(one)
		key := label.to_lower()
		if label != '' && key !in keys {
			keys[key] = true
			labels << label
		}
	}

	return labels.join(label_separator)
}

// add_track_label adds a label to the labels of a track, unless it has it
// already (known, as "<track ID> <label in lower case>"), and to the labels
// (see add_name).
fn add_track_label(mut db Db, mut known map[string]bool, mut labels map[string]bool, track_id string, written string) ! {
	label, parent := split_label_parent(written)
	if parent != '' {
		// The label is first written with its parent (if it has one), and the
		// parent is kept for the label that has none.
		add_name(mut db, 'labels', mut labels, label)!
		mut give := db.prepare("UPDATE labels_data SET parent = ? WHERE LOWER(name) = ? AND parent = ''")!
		give.query({
			'?1': vsql.new_varchar_value(parent)
			'?2': vsql.new_varchar_value(label.to_lower())
		})!
	}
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
	mix_genres_table,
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
	page_cache VARCHAR DEFAULT \'\' NOT NULL,
	page_cache_time TIMESTAMP WITH TIME ZONE,
	artist_key VARCHAR GENERATED ALWAYS AS (${name_key('artist')}),
	album_artist_key VARCHAR GENERATED ALWAYS AS (${name_key('album_artist')}),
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

// indexes are the indexes that the views join with, by their tables, and the
// ones of each ID that isn't a primary key (an ID that is, such as of a track,
// has the index of the key).
const indexes = {
	'mixes_data_id':           'mixes_data (id)'
	'mixes_data_cover':        'mixes_data (cover_id)'
	'groupings_data_cover':    'groupings_data (cover_id)'
	'mix_urls_mix':            'mix_urls (mix_id)'
	'track_urls_track':        'track_urls (track_id)'
	'mixes_data_artist':       'mixes_data (artist_key)'
	'mixes_data_album_artist': 'mixes_data (album_artist_key)'
	'mix_genres_genre':        'mix_genres (genre_key)'
	'mixes_data_grouping':     'mixes_data (grouping_key)'
	'tracks_data_artist':      'tracks_data (artist_key)'
	'tracklists_data_track':   'tracklists_data (track_id)'
	'track_labels_track':      'track_labels (track_id)'
	'track_labels_label':      'track_labels (label_key)'
}

// index_statements create the indexes (see indexes, and the keys of the
// url_tables) that a database doesn't have yet.
fn index_statements() []string {
	mut stmts := []string{}
	for name, on in indexes {
		stmts << 'CREATE INDEX IF NOT EXISTS ${name} ON ${on}'
	}
	for name, _ in url_tables {
		if key := url_key(name) {
			stmts << 'CREATE INDEX IF NOT EXISTS ${name}_key ON ${name} (${key})'
		}
	}

	return stmts
}

// make_indexes creates the indexes that a database doesn't have yet. As
// they're part of views_hash, a database whose indexes aren't the ones of this
// turnip has them made when its views are.
fn make_indexes(mut db Db) ! {
	for stmt in index_statements() {
		db.query(stmt)!
	}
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
fn read_track_labels(mut db Db, id string) ![]string {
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
fn cue_state(mut db Db) !map[string]string {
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
fn read_urls(mut db Db, table string, id string) ![]string {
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

	mut db := open_vsql(path)!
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
// estimated is true. Its loved column is dropped by migration_2, as a track is
// only loved as a track (in the tracks table).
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
// 2 was of a track of a tracklist, which has no ID now.
const mix_id_prefix = '1'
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
fn file_ids(mut db Db) !map[string]bool {
	mut ids := map[string]bool{}
	for row in db.query("SELECT id FROM mixes_data WHERE id <> ''")! {
		ids[row.get_string('ID')!] = true
	}

	return ids
}

// table_names returns the names in a table such as the artists, in lower case.
fn table_names(mut db Db, table string) !map[string]bool {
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
fn add_name(mut db Db, table string, mut names map[string]bool, name string) ! {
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
fn set_grouping_covers(mut db Db) ! {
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
fn track_ids(mut db Db) !map[string]string {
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
fn add_track(mut db Db, mut known map[string]string, mut used map[string]bool, name TrackName) !string {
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
fn open_db(path string) !&Db {
	if !os.exists(path) {
		return error('${path} does not exist, create it with: turnip init ${path}')
	}

	mut db := open_vsql(path)!
	check_db(mut db) or {
		db.close()
		return error('${path}: ${err.msg()}')
	}

	return db
}

// check_db is an error for what isn't a database of turnip, and for one that
// was made by a newer turnip. A database that was made by an older one has the
// migrations that it hasn't had.
fn check_db(mut db Db) ! {
	// This is on every open, so it has to be quick. Looking at the columns in
	// information_schema is not.
	db_version(mut db) or {
		return error('is not a database of turnip, create a new one with: turnip init')
	}
	migrate(mut db)!
}

// db_version is how many migrations a database has had.
fn db_version(mut db Db) !int {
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
fn migrate(mut db Db) ! {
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

// views_hash is what the views of the kinds (see kind_views) and the indexes
// (see index_statements) are, as a hash.
fn views_hash() string {
	mut stmts := kind_views()
	stmts << index_statements()
	return sha256.hexhash(stmts.join('\n'))
}

// make_views makes the views of the kinds (see kind_views) when they aren't
// what the database has (see views_hash): the ones that there are are dropped
// first. A database that has views without a hash of them (had_views, such as
// one whose views were made by hand) has them dropped too. They are counted again after (see count_view_rows).
fn make_views(mut db Db, had_views bool) !bool {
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

fn make_views_now(mut db Db, exist bool, hash string) ! {
	if exist {
		drop_kind_views(mut db)!
	}
	for stmt in kind_views() {
		db.query(stmt)!
	}
	make_indexes(mut db)!
	db.query('DELETE FROM turnip_views')!
	db.query('INSERT INTO turnip_views (hash) VALUES (${sql_text(hash)})')!
}

// drop_kind_views drops the views of the kinds that the database has.
fn drop_kind_views(mut db Db) ! {
	mut names := []string{}
	for row in db.query("SELECT table_name FROM information_schema.views WHERE table_schema = 'PUBLIC'")! {
		names << row.get_string('TABLE_NAME')!.to_lower()
	}
	for kind in kinds {
		if kind.name in names {
			db.query('DROP VIEW ${kind.name}')!
		}
	}
}

// count_view_rows sets how many rows each view of the app has (see
// View.row_count) to what its query has now. A view whose query doesn't run
// has none.
fn count_view_rows(mut db Db) ! {
	for view in read_views(mut db)! {
		kind := kind_of(view.kind) or { continue }
		// A view of all of its rows is counted from the tables, which is much
		// faster than running it, as that works out every field of every row.
		if view_is_all_rows(kind, view.query) {
			if count := kind_row_count(mut db, kind.name) {
				write_row_count(mut db, view.id, count)!
				continue
			}
		}
		rows := db.query(quote_names(view.query)) or {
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

// view_is_all_rows is if the query of a view has every row of its kind: a
// SELECT (without DISTINCT) from only the view of the kind, which has nothing
// but an ORDER BY after it.
fn view_is_all_rows(kind Kind, query string) bool {
	text := query.trim_space()
	list := select_list(text) or { return false }
	if text[..list.start].to_lower().contains('distinct') {
		return false
	}
	others := ['where', 'group', 'having', 'union', 'except', 'intersect', 'window', 'limit', 'offset',
		'fetch']
	mut words := others.clone()
	words << 'order'
	end := clause_words(text, words, list.end) or { text.len }
	from := text[list.end..end].trim_space()
	if !starts_with_word(from, ['from']) || from['from'.len..].trim_space().to_lower() != kind.name {
		return false
	}

	return clause_words(text, others, end) == none
}

// kind_row_counts are how to count the rows of each view of kind_views without
// working out its fields: the FROM of the view, without what is joined to it
// with LEFT JOIN (which doesn't change how many rows there are).
const kind_row_counts = {
	'mixes':     'SELECT COUNT(*) AS n FROM mixes_data m'
	'tracks':    'SELECT COUNT(*) AS n FROM tracks_data t'
	'artists':   'SELECT COUNT(*) AS n FROM artists_data a'
	'labels':    'SELECT COUNT(*) AS n FROM labels_data a'
	'genres':    'SELECT COUNT(*) AS n FROM genres_data g'
	'groupings': 'SELECT COUNT(*) AS n FROM groupings_data g'
}

// kind_row_count is how many rows the view of a kind has, or none for a kind
// that isn't in kind_row_counts.
fn kind_row_count(mut db Db, kind string) ?int {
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
// it is of (see Kind.prefix), such as mix_title. A tracklist is not a kind: it
// links the mixes and the tracks, which count each other through it (such as
// mix_track_count and track_mix_count). A mix also has mix_display_name, which is its name, or else its
// title, or else where its file is. No column of them is NULL, as no column of the tables is (see
// schema): what is calculated, such as the date that a mix was last listened
// to, is '' (or 0) without a value too. A mix without a cue sheet has a mix_track_count of 0,
// and the dates of a grouping are of the mixes that have one.
fn kind_views() []string {
	return [
		"CREATE VIEW mixes AS SELECT ${aliased('m', 'file_', ['path'])}, ${aliased('m', 'mix_', ['id'])}, ${aliased('m', 'file_', ['title'])},
	m.name AS mix_title,
	m.mix_full_title AS mix_full_title, m.mix_artist AS mix_artist, m.mix_date AS mix_date, m.mix_genre AS mix_genre, m.mix_source AS mix_source, m.mix_duration AS mix_duration,
	CASE WHEN m.name <> '' THEN m.name WHEN m.mix_full_title <> '' THEN m.mix_full_title WHEN m.title <> '' THEN m.title ELSE m.path END AS mix_display_name,
	${aliased('m', 'file_', ['artist', 'album', 'album_artist', 'composer', 'genre', 'grouping',
		'date', 'track_number', 'track_total', 'disc_number', 'disc_total', 'comment', 'format',
		'duration', 'bit_rate', 'sample_rate', 'channels', 'size', 'audio_modified_time', 'cue_path', 'cue_modified_time'])},
	m.new_path AS mix_new_path,
	CASE
		WHEN SUBSTRING(m.mix_date FROM 1 FOR 4) BETWEEN '0000' AND '9999' THEN SUBSTRING(m.mix_date FROM 1 FOR 4)
		ELSE ''
	END AS mix_year,
	(SELECT COUNT(*) FROM tracklists_data x WHERE x.mix_path = m.path) AS mix_track_count,
	(SELECT COALESCE(SUM(x.duration), 0) FROM tracklists_data x WHERE x.mix_path = m.path) AS mix_track_duration,
	m.cover_id AS file_cover,
	${aliased('m', 'file_', ['cover_format', 'cover_size', 'cover_width', 'cover_height'])},
	COALESCE((
		SELECT SUBSTRING(CAST(CAST(MAX(l.listened_time) AT LOCAL AS DATE) AS VARCHAR(20)) FROM 7 FOR 10)
		FROM listened l WHERE l.path = m.path
	), '') AS mix_listened_time,
	(SELECT COUNT(*) FROM listened l WHERE l.path = m.path) AS mix_listened_count,
	(SELECT COUNT(*) FROM listened l WHERE l.path = m.path) * m.duration AS mix_listened_duration,
	EXISTS (SELECT 1 FROM listened l WHERE l.path = m.path) AS mix_listened,
	${aliased('m', 'mix_', ['loved', 'episode', 'location', 'tracklist'])},
	COALESCE(BINARY_TO_TEXT(DECOMPRESS(m.page_gzip)), '') AS mix_page_cache,
	COALESCE(${local_time('m.page_cache_time')}, '') AS mix_page_cache_time,
	${urls_or_empty('mix_', 'mix_urls', 'mix_id', 'm.id')},
	${prefixed_times('mix_', 'm')}
FROM mixes_data m",
		"CREATE VIEW tracks AS SELECT ${aliased('t', 'track_', ['id', 'artist', 'title', 'version'])},
	(SELECT COUNT(DISTINCT x.mix_path) FROM tracklists_data x WHERE x.track_id = t.id) AS track_mix_count,
	(
		SELECT COALESCE(SUM(m.duration), 0) FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path
		WHERE x.track_id = t.id AND NOT EXISTS (
			SELECT 1 FROM tracklists_data y
			WHERE y.mix_path = x.mix_path AND y.track_id = x.track_id AND y.track_number < x.track_number
		)
	) AS track_mix_duration,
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
	(
		SELECT COALESCE(SUM(m.duration), 0) FROM mixes_data m
		WHERE m.artist_key = LOWER(a.name) OR m.album_artist_key = LOWER(a.name)
	) AS artist_mix_duration,
	(SELECT COUNT(*) FROM tracks_data t WHERE t.artist_key = LOWER(a.name)) AS artist_track_count,
	(
		SELECT COALESCE(SUM(x.duration), 0) FROM tracklists_data x JOIN tracks_data t ON t.id = x.track_id
		WHERE t.artist_key = LOWER(a.name)
	) AS artist_track_duration,
	a.notes AS artist_notes, a.loved AS artist_loved,
	${urls_or_empty('artist_', 'artist_urls', 'artist_key', 'LOWER(a.name)')},
	${prefixed_times('artist_', 'a')}
FROM artists_data a',
		'CREATE VIEW labels AS SELECT a.name AS label_name,
	(SELECT COUNT(*) FROM track_labels l WHERE l.label_key = LOWER(a.name)) AS label_track_count,
	(
		SELECT COALESCE(SUM(x.duration), 0) FROM tracklists_data x JOIN track_labels l ON l.track_id = x.track_id
		WHERE l.label_key = LOWER(a.name)
	) AS label_track_duration,
	a.notes AS label_notes, a.loved AS label_loved,
	${urls_or_empty('label_', 'label_urls', 'label_key', 'LOWER(a.name)')},
	${prefixed_times('label_', 'a')}
FROM labels_data a',
		'CREATE VIEW genres AS SELECT g.name AS genre_name,
	(SELECT COUNT(*) FROM mix_genres x WHERE x.genre_key = LOWER(g.name)) AS genre_mix_count,
	(
		SELECT COALESCE(SUM(m.duration), 0) FROM mix_genres x JOIN mixes_data m ON m.path = x.mix_path
		WHERE x.genre_key = LOWER(g.name)
	) AS genre_mix_duration,
	(
		SELECT COUNT(*) FROM mix_genres x
		WHERE x.genre_key = LOWER(g.name) AND EXISTS (SELECT 1 FROM listened l WHERE l.path = x.mix_path)
	) AS genre_listened_count,
	(
		SELECT COALESCE(SUM(m.duration), 0) FROM mix_genres x JOIN mixes_data m ON m.path = x.mix_path
		WHERE x.genre_key = LOWER(g.name) AND EXISTS (SELECT 1 FROM listened l WHERE l.path = x.mix_path)
	) AS genre_listened_duration,
	(
		SELECT COALESCE(SUM(m.size), 0) FROM mix_genres x JOIN mixes_data m ON m.path = x.mix_path
		WHERE x.genre_key = LOWER(g.name)
	) AS genre_size,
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
	(SELECT COALESCE(SUM(m.duration), 0) FROM mixes_data m WHERE m.grouping_key = LOWER(g.name)) AS grouping_mix_duration,
	(
		SELECT COUNT(*) FROM mixes_data m
		WHERE m.grouping_key = LOWER(g.name) AND EXISTS (SELECT 1 FROM listened l WHERE l.path = m.path)
	) AS grouping_listened_count,
	(
		SELECT COALESCE(SUM(m.duration), 0) FROM mixes_data m
		WHERE m.grouping_key = LOWER(g.name) AND EXISTS (SELECT 1 FROM listened l WHERE l.path = m.path)
	) AS grouping_listened_duration,
	(
		SELECT COUNT(DISTINCT x.track_id)
		FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path
		WHERE m.grouping_key = LOWER(g.name)
	) AS grouping_track_count,
	(
		SELECT COALESCE(SUM(x.duration), 0)
		FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path
		WHERE m.grouping_key = LOWER(g.name)
	) AS grouping_track_duration,
	(SELECT COALESCE(SUM(m.size), 0) FROM mixes_data m WHERE m.grouping_key = LOWER(g.name)) AS grouping_size,
	g.notes AS grouping_notes, g.cover_id AS grouping_cover_id, g.loved AS grouping_loved,
	${urls_or_empty('grouping_', 'grouping_urls', 'grouping_key', 'LOWER(g.name)')},
	${prefixed_times('grouping_', 'g')}
FROM groupings_data g",
	]
}
