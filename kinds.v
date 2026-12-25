module main

import math
import strconv
import strings
import time
import term
import elliotchance.vsql.vsql

// Everything is listed with a query, which is SQL that is run on the database
// as it's written, such as:
//
//   SELECT mix_artist, mix_title FROM mixes WHERE mix_artist LIKE '%cool%' ORDER BY mix_title
//
// A kind is a kind of thing that is listed (such as the mixes), which is a
// view of the database (see data_table). It has a query that lists all of them, and it knows
// how each of its fields is shown.

// FieldKind is how the values of a field are shown.
enum FieldKind {
	text
	// name is an artist or a title, where one that isn't known is "ID".
	name
	// version is the version of a track, see unknown_version.
	version
	number
	date
	// textbox is text of several lines.
	textbox
	// timestamp is seconds since 1970, which are shown as a local date and
	// time.
	timestamp
	// duration is seconds that are shown as H:MM:SS.
	duration
	// size is bytes.
	size
	// love is true or false, which is shown as a heart.
	loved
	// listened is true or false, which is shown as a tick.
	listened
	// cover is the ID of a cover, which the app shows as its image.
	cover
	// id is an ID, which the app doesn't show: it's what the links of a row
	// are made from.
	id
	// labels are the labels of a track (see label_separator), which the app
	// shows as links to the tracks that have each of them.
	labels
	// urls is addresses, one per line, which the app shows as links.
	urls
	// genres are the genres of a mix (see genre_separator), which the app shows
	// as links to the mixes that have each of them.
	genres
}

// type_name is how a field is shown and what it can be, which is its type in
// the fields table. It's not the type of its column.
fn (kind FieldKind) type_name() string {
	return match kind {
		.text { 'text' }
		.textbox { 'textbox' }
		.name { 'name' }
		.version { 'version' }
		.number { 'number' }
		.date { 'date' }
		.timestamp { 'timestamp' }
		.duration { 'duration' }
		.size { 'size' }
		.loved { 'heart' }
		.listened { 'tick' }
		.cover { 'cover' }
		.id { 'id' }
		.urls { 'urls' }
		.labels { 'labels' }
		.genres { 'genres' }
	}
}

// is_number is if the values are aligned to the right.
fn (kind FieldKind) is_number() bool {
	return kind in [.number, .duration, .size]
}

// Field is a column of the table of a kind.
struct Field {
	name        string
	kind        FieldKind
	description string
}

// Kind is a kind of thing that is listed, such as the mixes.
struct Kind {
	// name is what they are called, which is also the name of the view and of
	// the command that lists them. one is what one of them is called.
	name string
	one  string
	// prefix is what each of its own fields starts with, such as "mix_", so
	// that no two kinds have a field of the same name, and a field of another
	// kind that a view has is as that kind
	// has it.
	prefix string
	// key is the field that says which one a row is, which a query has to
	// select to set a field of what it lists.
	key    string
	fields []Field
	// cli_fields are the fields of the query that the command runs without one,
	// and app_fields are those of the query that a new tab of the app has.
	cli_fields []string
	app_fields []string
	// order is the ORDER BY of those queries.
	order string
	// example is a query that is shown as an example.
	example string
}

const url_count_description = 'How many addresses (URLs) it has.'
const urls_description = 'Its addresses (URLs), one per line. The app shows them as links.'
const love_description = 'If it is loved. This only exists in the database. In the app it is a heart that sets it.'
const added_time_description = 'When it was added to the database, as the local date and time such as 2026-12-06 19:50:32, which compare in order as text.'
const modified_time_description = 'When it was last changed in the database, as the local date and time such as 2026-12-06 19:50:32, which compare in order as text.'
const notes_description = 'Notes about it. They only exist in the database.'

const mixes_kind = Kind{
	name:       'mixes'
	one:        'mix'
	prefix:     'mix_'
	key:        'mix_id'
	fields:     [
		Field{'mix_loved', .loved, love_description},
		Field{'file_cover', .cover, 'Its cover art, as the ID of its cover in the covers table, which is a small copy of it. The app shows the image. It is set to an image (a JPEG or a PNG, or another that is made a JPEG, such as a WebP) from a file or an address, such as -set-cover=~/art.jpg, which is written to the file, and an empty value removes it.'},
		Field{'mix_id', .id, 'The ID of the mix, which never changes. In the app it is the Edit link.'},
		Field{'file_grouping', .text, 'The grouping, such as the radio show that it is an episode of.'},
		Field{'mix_tracklist', .textbox, 'Its tracklist, one track per line, such as "[0:05:30] 2. Artist - Title (Version) [Label] {Comment}". An estimated time is written "[~0:05:30]", and one that is left out is estimated. Setting it writes its cue sheet (a new one next to the file without one), and the tracks are numbered from 1 in their order.'},
		Field{'mix_episode', .text, 'The episode of its grouping, such as 291. It can be any text. This only exists in the database.'},
		Field{'mix_location', .text, 'Where it was played, such as "Ziggo Dome Amsterdam, Netherlands". It can be any text. This only exists in the database.'},
		Field{'file_track_number', .number, 'The track number.'},
		Field{'file_track_total', .number, 'How many tracks the file says there are where its track number is from. This is not how many tracks the mix has.'},
		Field{'file_disc_number', .number, 'The disc number.'},
		Field{'file_disc_total', .number, 'How many discs the file says there are.'},
		Field{'file_artist', .name, 'The artist.'},
		Field{'file_album_artist', .text, 'The album artist.'},
		Field{'file_title', .text, 'The title.'},
		Field{'mix_title', .text, 'The title of the mix, such as "Colorcast 291: Guest Mix", which is usually its source, episode and any subtitle, without its artist or its date. It is from where the mix was imported, whatever the tags of its file are. It can be any text. This only exists in the database.'},
		Field{'mix_full_title', .text, 'The whole title of the mix as it was imported, without any change: the artist, the title and the date together. This only exists in the database.'},
		Field{'mix_artist', .name, 'The artist (or artists) of the mix, as it was imported, whatever the tag of its file is. This only exists in the database.'},
		Field{'mix_date', .date, 'The date of the mix as YYYY, YYYY-MM or YYYY-MM-DD, as it was imported, whatever the tag of its file is. This only exists in the database.'},
		Field{'mix_source', .text, 'The source of the mix, such as the radio show that it is an episode of, as it was imported, whatever the grouping of its file is. This only exists in the database.'},
		Field{'mix_genre', .text, 'The genres of the mix, such as "Trance, Progressive House", as they were imported, whatever the tag of its file is. This only exists in the database.'},
		Field{'mix_duration', .duration, 'How long the mix is as it was imported, in seconds (shown as H:MM:SS), which is set from a time such as 1:59:47. It is not the duration of the file (see file_duration). This only exists in the database.'},
		Field{'mix_new_path', .text, 'Where turnip organize would move the file to, from the root directory and the file name in the settings. It is the same as file_path when the file is already there, and empty when the root directory is not set. It is calculated whenever the mixes or those settings change.'},
		Field{'mix_display_name', .text, 'What the mix is shown as: its title, or else its whole title, or else the title of its file, or else where its file is.'},
		Field{'file_album', .text, 'The album.'},
		Field{'file_date', .date, 'The date as YYYY, YYYY-MM or YYYY-MM-DD, which compare in order as text.'},
		Field{'mix_year', .text, 'The year of the date of the mix, such as 2026, or empty without one.'},
		Field{'file_genre', .genres, 'The genres, such as "Trance, Progressive House". A tag can have several values, which are each a genre, and so is each part of a value between commas. Each is a genre of its own (see the genres).'},
		Field{'file_comment', .textbox, 'The comment.'},
		Field{'file_composer', .text, 'The composer.'},
		Field{'file_duration', .duration, 'How long it is in seconds, which is shown as H:MM:SS.'},
		Field{'mix_track_count', .number, 'How many tracks its tracklist (the cue sheet) has, which is 0 without one.'},
		Field{'mix_track_duration', .duration, 'How long the tracks of its tracklist play for, in seconds (shown as H:MM:SS), which is its duration from the start of the first track, and 0 without a tracklist.'},
		Field{'mix_listened_time', .date, 'The date that it was last listened to, which is empty if it never was.'},
		Field{'mix_listened_count', .number, 'How many times it was listened to.'},
		Field{'mix_listened_duration', .duration, 'How long it has been listened to, in seconds (shown as H:MM:SS), which is its duration for each time that it was listened to.'},
		Field{'mix_listened', .listened, 'If it was ever listened to. In the app it is a tick that adds a listen, and changes them once it has any. It is set to true (a listen now), a date (a listen on that day), undo (removes the last listen) or false (removes all of them).'},
		Field{'file_path', .text, 'Where the file is.'},
		Field{'file_format', .text, 'The format of the audio, such as mp3.'},
		Field{'file_bit_rate', .number, 'The bits per second.'},
		Field{'file_sample_rate', .number, 'The samples per second.'},
		Field{'file_channels', .number, 'How many channels the audio has.'},
		Field{'file_size', .size, 'The size of the file in bytes, which is shown as MB or GB.'},
		Field{'file_audio_modified_time', .timestamp, 'When the audio file was last changed, in seconds since 1970, which is shown as a local date and time.'},
		Field{'file_cue_modified_time', .timestamp, 'When the cue sheet was last changed, as it was when a sync last loaded it, in seconds since 1970, which is shown as a local date and time. It is 0 (shown as nothing) without a cue sheet. A sync only loads a cue sheet again when this is not the time it has now.'},
		Field{'file_cue_path', .text, 'Where its cue sheet is, which is empty without one.'},
		Field{'file_cover_format', .text, 'The format of the cover art in the file, such as jpeg or png.'},
		Field{'file_cover_size', .size, 'The size of the cover art in the file, in bytes.'},
		Field{'file_cover_width', .number, 'The width of the cover art in the file, in pixels.'},
		Field{'file_cover_height', .number, 'The height of the cover art in the file, in pixels.'},
		Field{'mix_page_cache', .textbox, 'The whole page of its tracklist on 1001Tracklists, as the browser had it when it was sent with the bookmark (or turnip import), which the fields are read from. It is kept so that it can be read again (see turnip import). This only exists in the database.'},
		Field{'mix_page_cache_time', .date, 'When the page of its tracklist (mix_page_cache) was kept, as the local date and time such as 2026-12-06 19:50:32, which compare in order as text. It is empty without one.'},
		Field{'mix_url_count', .number, url_count_description},
		Field{'mix_urls', .urls, urls_description},
		Field{'mix_added_time', .date, added_time_description},
		Field{'mix_modified_time', .date, modified_time_description},
	]
	cli_fields: ['mix_loved', 'mix_id', 'file_grouping', 'file_track_number', 'file_artist',
		'file_title', 'file_date', 'file_genre', 'file_duration', 'mix_track_count', 'mix_listened_time']
	app_fields: ['mix_id', 'file_cover', 'mix_loved', 'mix_listened', 'file_grouping', 'file_artist',
		'file_title', 'file_date', 'file_genre', 'file_duration', 'mix_track_count', 'mix_urls']
	order:      "file_grouping = '', file_grouping, file_date, file_track_number, file_title"
	example:    "SELECT file_artist, file_title, file_duration FROM mixes WHERE file_date >= '2026' AND file_genre LIKE '%Progressive%' ORDER BY file_duration DESC"
}

const genres_kind = Kind{
	name:       'genres'
	one:        'genre'
	prefix:     'genre_'
	key:        'genre_name'
	fields:     [
		Field{'genre_loved', .loved, love_description},
		Field{'genre_name', .text, 'The name of the genre, which is empty for the mixes that have no genre.'},
		Field{'genre_mix_count', .number, 'How many mixes have the genre.'},
		Field{'genre_mix_duration', .duration, 'How long those mixes are together, in seconds (shown as H:MM:SS).'},
		Field{'genre_listened_count', .number, 'How many of those mixes have been listened to.'},
		Field{'genre_listened_duration', .duration, 'How long those mixes that have been listened to are together, in seconds (shown as H:MM:SS).'},
		Field{'genre_size', .size, 'The size of the files of those mixes, in bytes.'},
		Field{'genre_url_count', .number, url_count_description},
		Field{'genre_urls', .urls, urls_description},
		Field{'genre_added_time', .date, added_time_description},
		Field{'genre_modified_time', .date, modified_time_description},
	]
	cli_fields: ['genre_loved', 'genre_name', 'genre_mix_count', 'genre_size']
	app_fields: ['genre_loved', 'genre_name', 'genre_mix_count', 'genre_size']
	order:      'genre_name'
	example:    'SELECT genre_name, genre_mix_count FROM genres WHERE genre_mix_count > 1 ORDER BY genre_mix_count DESC'
}

const groupings_kind = Kind{
	name:       'groupings'
	one:        'grouping'
	prefix:     'grouping_'
	key:        'grouping_name'
	fields:     [
		Field{'grouping_loved', .loved, love_description},
		Field{'grouping_cover_id', .cover, 'The ID of its cover in the covers table, which is the cover of the first of its mixes that had one.'},
		Field{'grouping_name', .text, 'The name of the grouping, which is empty for the mixes that have no grouping.'},
		Field{'grouping_earliest_date', .date, 'The first date of its mixes.'},
		Field{'grouping_latest_date', .date, 'The last date of its mixes.'},
		Field{'grouping_mix_count', .number, 'How many mixes have the grouping.'},
		Field{'grouping_mix_duration', .duration, 'How long those mixes are together, in seconds (shown as H:MM:SS).'},
		Field{'grouping_listened_count', .number, 'How many of those mixes have been listened to.'},
		Field{'grouping_listened_duration', .duration, 'How long those mixes that have been listened to are together, in seconds (shown as H:MM:SS).'},
		Field{'grouping_track_count', .number, 'How many tracks are in the tracklists of those mixes, where the same track in several of them is one.'},
		Field{'grouping_track_duration', .duration, 'How long the tracks in the tracklists of those mixes play for together, in seconds (shown as H:MM:SS), where a track in several of them counts each time.'},
		Field{'grouping_size', .size, 'The size of the files of those mixes, in bytes.'},
		Field{'grouping_notes', .textbox, notes_description},
		Field{'grouping_url_count', .number, url_count_description},
		Field{'grouping_urls', .urls, urls_description},
		Field{'grouping_added_time', .date, added_time_description},
		Field{'grouping_modified_time', .date, modified_time_description},
	]
	cli_fields: ['grouping_loved', 'grouping_name', 'grouping_earliest_date', 'grouping_latest_date',
		'grouping_mix_count', 'grouping_listened_count', 'grouping_track_count', 'grouping_size',
		'grouping_notes']
	app_fields: ['grouping_cover_id', 'grouping_loved', 'grouping_name', 'grouping_earliest_date',
		'grouping_latest_date', 'grouping_mix_count', 'grouping_listened_count', 'grouping_track_count',
		'grouping_size', 'grouping_notes', 'grouping_urls']
	order:      'grouping_name'
	example:    "SELECT grouping_name, grouping_mix_count, grouping_latest_date FROM groupings WHERE grouping_mix_count > 10 AND grouping_latest_date >= '2026'"
}

const artists_kind = Kind{
	name:       'artists'
	one:        'artist'
	prefix:     'artist_'
	key:        'artist_name'
	fields:     [
		Field{'artist_loved', .loved, love_description},
		Field{'artist_name', .text, 'The name of the artist, as it was first written.'},
		Field{'artist_mix_count', .number, 'How many mixes have the artist, as their artist or their album artist.'},
		Field{'artist_mix_duration', .duration, 'How long those mixes are together, in seconds (shown as H:MM:SS).'},
		Field{'artist_track_count', .number, 'How many tracks have the artist.'},
		Field{'artist_track_duration', .duration, 'How long those tracks play for in the tracklists of the mixes together, in seconds (shown as H:MM:SS), where a track in several of them counts each time.'},
		Field{'artist_notes', .textbox, notes_description},
		Field{'artist_url_count', .number, url_count_description},
		Field{'artist_urls', .urls, urls_description},
		Field{'artist_added_time', .date, added_time_description},
		Field{'artist_modified_time', .date, modified_time_description},
	]
	cli_fields: ['artist_loved', 'artist_name', 'artist_mix_count', 'artist_track_count', 'artist_notes']
	app_fields: ['artist_loved', 'artist_name', 'artist_mix_count', 'artist_track_count', 'artist_notes',
		'artist_urls']
	order:      'artist_name'
	example:    "SELECT artist_name, artist_track_count FROM artists WHERE artist_mix_count = 0 AND artist_name LIKE 'A%' ORDER BY artist_track_count DESC"
}

const labels_kind = Kind{
	name:       'labels'
	one:        'label'
	prefix:     'label_'
	key:        'label_name'
	fields:     [
		Field{'label_loved', .loved, love_description},
		Field{'label_name', .text, 'The name of the label, as it was first written.'},
		Field{'label_track_count', .number, 'How many tracks have the label (see the labels of a track).'},
		Field{'label_track_duration', .duration, 'How long those tracks play for in the tracklists of the mixes together, in seconds (shown as H:MM:SS), where a track in several of them counts each time.'},
		Field{'label_notes', .textbox, notes_description},
		Field{'label_url_count', .number, url_count_description},
		Field{'label_urls', .urls, urls_description},
		Field{'label_added_time', .date, added_time_description},
		Field{'label_modified_time', .date, modified_time_description},
	]
	cli_fields: ['label_loved', 'label_name', 'label_track_count', 'label_notes']
	app_fields: ['label_loved', 'label_name', 'label_track_count', 'label_notes', 'label_urls']
	order:      'label_name'
	example:    'SELECT label_name, label_track_count FROM labels WHERE label_track_count > 1 ORDER BY label_track_count DESC'
}

const tracks_kind = Kind{
	name:       'tracks'
	one:        'track'
	prefix:     'track_'
	key:        'track_id'
	fields:     [
		Field{'track_loved', .loved, love_description},
		Field{'track_id', .id, 'The ID of the track, which never changes.'},
		Field{'track_artist', .name, 'The artist, which is empty for one that is not known.'},
		Field{'track_title', .name, 'The title, which is empty for one that is not known.'},
		Field{'track_version', .version, 'The version, such as the remix.'},
		Field{'track_mix_count', .number, 'How many mixes have the track in their tracklist.'},
		Field{'track_mix_duration', .duration, 'How long those mixes are together, in seconds (shown as H:MM:SS).'},
		Field{'track_labels', .labels, 'The labels of the track, such as "DRUMCODE / ARMADA". Each label in the square brackets of the track in a tracklist (several are written with " / " between them) is added, and a label is never removed by a sync.'},
		Field{'track_url_count', .number, url_count_description},
		Field{'track_urls', .urls, urls_description},
		Field{'track_added_time', .date, added_time_description},
		Field{'track_modified_time', .date, modified_time_description},
	]
	cli_fields: ['track_loved', 'track_id', 'track_artist', 'track_title', 'track_version',
		'track_labels', 'track_mix_count']
	app_fields: ['track_loved', 'track_artist', 'track_title', 'track_version', 'track_labels',
		'track_mix_count', 'track_urls', 'track_id']
	order:      'track_artist, track_title, track_version'
	example:    "SELECT track_artist, track_title, track_mix_count FROM tracks WHERE track_artist LIKE '%Aly%' AND track_mix_count > 1"
}

// kinds are the kinds in the order of the tabs of a new database.
const kinds = [genres_kind, groupings_kind, artists_kind, labels_kind, mixes_kind, tracks_kind]

// kind_of is the kind that has a name, such as "mixes".
fn kind_of(name string) ?Kind {
	for kind in kinds {
		if kind.name == name {
			return kind
		}
	}

	return none
}

// short is the name of a field of the kind without its prefix, which is the
// name that it is set by (such as "title" of "mix_title", see set_name).
fn (k Kind) short(column string) string {
	return column.trim_string_left(k.prefix)
}

// file_prefix is what the fields of the audio file of a mix start with (such as
// file_title), as the fields of the mix itself start with mix_. Both are fields of
// the mixes.
const file_prefix = 'file_'

// owns is if a column is a field of the kind, from its prefix.
fn (k Kind) owns(column string) bool {
	return column.starts_with(k.prefix) || (k.name == 'mixes' && column.starts_with(file_prefix))
}

// has_field is if the kind has a field with a short name (see short), such as
// "title" or "file_title" of the mixes.
fn (k Kind) has_field(short string) bool {
	return k.fields.any(it.name == k.column(short) || (k.owns(short) && it.name == short))
}

// column is the field of the kind that has a short name (see short).
fn (k Kind) column(short string) string {
	return k.prefix + short
}

// owner is the kind that a field is of, from its prefix, such as the mixes for
// mix_title.
fn owner(column string) ?Kind {
	for kind in [mixes_kind, tracks_kind, artists_kind, labels_kind, genres_kind, groupings_kind] {
		if kind.owns(column) {
			return kind
		}
	}

	return none
}

// field_kind is how a column of a result is shown, which is as text if it's
// not a field of the kind (such as COUNT(*)). Any column whose name ends with
// duration is one, such as the field of another kind, or SUM(file_duration) AS
// total_duration.
fn (k Kind) field_kind(column string) FieldKind {
	for field in k.fields {
		if field.name == column {
			return field.kind
		}
	}
	if column.to_lower().ends_with('duration') {
		return .duration
	}

	return .text
}

// sorted_fields is the fields in the order of their names, which is how they
// are listed where they are described.
fn (k Kind) sorted_fields() []Field {
	mut fields := k.fields.clone()
	fields.sort(a.name < b.name)

	return fields
}

// select_from is a query of the kind with fields, a condition (or all of them
// without one) and the order of the kind. Each clause is on its own line.
fn (k Kind) select_from(fields []string, where string) string {
	condition := if where == '' { '' } else { '\nWHERE ${where}' }

	return 'SELECT ${fields.join(', ')}\nFROM ${k.name}${condition}\nORDER BY ${k.order}'
}

// cli_query is the query that the command of the kind runs without one.
fn (k Kind) cli_query() string {
	return k.select_from(k.cli_fields, '')
}

// app_query is the query that a view of the kind has at first, unless the
// settings have another (see default_query_setting). A view shows all of the
// rows of its query, so it has a LIMIT (see default_view_limit). Its WHERE is
// "WHERE true", which is there to be changed, and which a condition takes the
// place of (see with_condition).
fn (k Kind) app_query() string {
	return k.select_from(k.app_fields, 'true') + '\nLIMIT ${default_view_limit}'
}

// default_view_limit is how many rows the query that a view has at first lists.
const default_view_limit = 100

// command_query is the query for the arguments of the command of a kind, which
// are joined with spaces: the query itself if they are a SELECT (or WITH), and
// otherwise an expression that only the rows it's true of are listed by, in
// cli_query (see with_condition), such as "mix_loved". Nothing is all of them.
fn (k Kind) command_query(args []string) string {
	return query_for(k.cli_query(), args.join(' '))
}

// check_given is an error for what is given as a query that is neither a
// SELECT nor an expression, as it starts as a clause does (such as
// "WHERE mix_loved", which is "mix_loved" now).
fn check_given(given string) ! {
	text := given.trim_space()
	// A statement that changes something isn't run (see run_query).
	if starts_with_word(text, ['delete', 'update', 'insert', 'drop', 'create', 'alter', 'truncate']) {
		return error('a query has to be a SELECT (or an expression of the rows that it lists), such as: ${mixes_kind.example}')
	}
	if starts_with_word(text, query_clauses) {
		word := text.all_before(' ').to_upper()
		return error('"${text}" is neither a SELECT nor an expression. An expression is without ${word} (such as "${if word == 'WHERE' {
			text.all_after(' ').trim_space()
		} else {
			'mix_loved'
		}}"), and a SELECT has its own ${word}')
	}
}

// query_for is a query for what is given: itself if it's a SELECT (or WITH),
// and otherwise an expression that is the condition of the query (see
// with_condition). Nothing is the query as it is.
fn query_for(query string, given string) string {
	text := given.trim_space()
	if text == '' {
		return query
	}
	if is_select(text) {
		return text
	}

	return with_condition(query, text)
}

// keys_query is cli_query of only the rows that have the keys, such as the ones
// that were changed. So many that an IN would be slower are filtered out after,
// by the caller (see max_in_list).
fn (k Kind) keys_query(keys []string) string {
	if keys.len == 0 || keys.len > max_in_list {
		return k.cli_query()
	}

	return k.command_query(['${k.key} IN (${keys.map(sql_text(it)).join(', ')})'])
}

// key_query is command_query with only the key of the kind selected, which is
// what is needed to find the rows that something is done to (such as setting
// their fields). Only the key is then calculated, rather than every field. A
// query whose columns are not one per row (DISTINCT, GROUP BY, HAVING or a
// UNION) or that isn't a SELECT stays as it is, so it has to select the key
// (see result_keys).
fn (k Kind) key_query(args []string) string {
	query := k.command_query(args)
	list := select_list(query) or { return query }
	if query[..list.start].to_lower().contains('distinct') {
		return query
	}
	if _ := clause_words(query, ['group', 'having', 'union', 'except', 'intersect', 'window'],
		list.end)
	{
		return query
	}

	return '${query[..list.start]} ${k.key}\n${query[list.end..]}'
}

// find_keys are the keys of the rows of the kind that the arguments of its
// command list (see key_query), in their order. An ORDER BY of a column that
// only the query names (such as "ORDER BY n" of "COUNT(*) AS n") is left out,
// so they are in no order, unless which rows they are depends on it (with a
// LIMIT, an OFFSET or a FETCH), and then the query is run as it is.
fn (k Kind) find_keys(db_path string, args []string) ![]string {
	query := k.key_query(args)
	if result := run_query(db_path, query) {
		return result_keys(result, k.key)
	}
	if _ := clause_words(query, ['limit', 'offset', 'fetch'], 0) {
		return result_keys(run_query(db_path, k.command_query(args))!, k.key)
	}
	if order := clause_words(query, ['order'], 0) {
		if result := run_query(db_path, query[..order].trim_right(' \t\n\r')) {
			return result_keys(result, k.key)
		}
	}

	return result_keys(run_query(db_path, k.command_query(args))!, k.key)
}

// query_clauses are the words that what follows the FROM of a query can start
// with.
const query_clauses = ['where', 'order', 'group', 'limit', 'offset', 'fetch']

// starts_with_word is if text starts with one of the words, without its case.
fn starts_with_word(text string, words []string) bool {
	word := text.trim_space().to_lower()

	return words.any(word == it || (word.starts_with(it) && !(word[it.len].is_letter()
		|| word[it.len].is_digit() || word[it.len] == `_`)))
}

// is_select is if a query starts as one that only reads.
fn is_select(query string) bool {
	return starts_with_word(query, ['select', 'with'])
}

// sql_text is a string of SQL for some text, such as 'Above & Beyond'.
fn sql_text(text string) string {
	return "'" + text.replace("'", "''") + "'"
}

// label_condition is the condition of a query of the tracks that have a label (see track_labels_table), whatever its case.
fn label_condition(label string) string {
	return 'track_id IN (SELECT track_id FROM track_labels WHERE label_key = ${sql_text(label.trim_space().to_lower())})'
}

// mix_tracks_condition is the condition of a query of the tracks that are in
// the tracklist of a mix, by its ID. A tracklist is not a kind of its own: it
// is what links the tracks and the mixes.
fn mix_tracks_condition(mix_id string) string {
	return 'track_id IN (SELECT x.track_id FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path WHERE m.id = ${sql_text(mix_id)})'
}

// grouping_tracks_condition is the condition of a query of the tracks that are
// in the tracklist of a mix of a grouping, whatever its case.
fn grouping_tracks_condition(grouping string) string {
	return 'track_id IN (SELECT x.track_id FROM tracklists_data x JOIN mixes_data m ON m.path = x.mix_path WHERE m.grouping_key = ${sql_text(grouping.trim_space().to_lower())})'
}

// track_mixes_condition is the condition of a query of the mixes that have a
// track in their tracklist, by its ID.
fn track_mixes_condition(track_id string) string {
	return 'file_path IN (SELECT mix_path FROM tracklists_data WHERE track_id = ${sql_text(track_id)})'
}

// genre_condition is the condition of a query of the mixes
// that have a genre (see mix_genres_table), whatever its case. Those that have
// no genre have the one with an empty name.
fn genre_condition(genre string) string {
	return 'file_path IN (SELECT mix_path FROM mix_genres WHERE genre_key = ${sql_text(genre.trim_space().to_lower())})'
}

// equals is the condition for a column to be a value, where no value is ''.
fn equals(column string, value string) string {
	return '${column} = ${sql_text(value)}'
}

// Cell is a value of a row of a result.
struct Cell {
	// text is the value as text, which is empty for NULL.
	text string
	null bool
}

// QueryResult is the rows of a query.
struct QueryResult {
	// columns are the names of the columns, in lower case.
	columns []string
	rows    [][]Cell
}

// run_query runs a query, which has to be one that only reads.
fn run_query(db_path string, query string) !QueryResult {
	if !is_select(query) {
		return error('a query has to be a SELECT (or an expression of the rows that it lists), such as: ${mixes_kind.example}')
	}

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	// Only what is wrong with the query, without the number of the error.
	mut result := db.query(quote_names(query)) or { return error(err.msg()) }
	// A column of "*" has the name of its table before it.
	columns := result.columns
	mut rows := [][]Cell{}
	for row in result {
		mut cells := []Cell{}
		for column in columns {
			value := row.get_column(column)!
			cells << Cell{
				text: cell_text(value)
				null: value.is_null
			}
		}
		rows << cells
	}

	return QueryResult{
		columns: columns.map(it.name.str().all_after_last('.').trim('"').to_lower())
		rows:    rows
	}
}

// cell_text is the text of a value of a result: "true" or "false" for a
// boolean, a number without an exponent that says nothing, and empty for NULL.
fn cell_text(value vsql.Value) string {
	text := text_of(value)
	if value.typ.typ == .is_boolean {
		return text.to_lower()
	}
	if value.typ.typ in [.is_double_precision, .is_real] && text.ends_with('e0') {
		return text[..text.len - 2]
	}

	return text
}

// index is where a column is in the rows, or -1 if the result doesn't have it.
fn (r QueryResult) index(column string) int {
	return r.columns.index(column)
}

// text is the text of a column of a row, or none if the result doesn't have
// the column.
fn (r QueryResult) text(row int, column string) ?string {
	i := r.index(column)
	if i < 0 {
		return none
	}

	return r.rows[row][i].text
}

// is_true is if the text of a boolean is true.
fn is_true(text string) bool {
	return text.to_lower() in ['true', 't', '1']
}

// shown is a value as it's printed by a command.
fn (k Kind) shown(column string, cell Cell) string {
	kind := k.field_kind(column)
	if cell.text == '' {
		return if kind == .name { shown_name('') } else { '' }
	}

	return match kind {
		.loved { shown_love(is_true(cell.text)) }
		.listened {
			if is_true(cell.text) { '✓' } else { '' }
		}
		.duration {
			// A query can have its own text with a name such as total_duration.
			if is_seconds(cell.text) { format_duration(cell.text.f64()) } else { cell.text }
		}
		.size { format_size(cell.text.i64()) }
		.version { shown_version(cell.text) }
		.timestamp {
			if cell.text.i64() == 0 { '' } else { time.unix(cell.text.i64()).local().format_ss() }
		}
		// One line, as a row is.
		.textbox { cell.text.replace('\n', ' ') }
		// One line, as a row is.
		.urls { cell.text.replace('\n', ' ') }
		else { cell.text }
	}
}

// italic is text in italics, if the terminal can show that.
fn italic(text string) string {
	return if term.can_show_color_on_stdout() { term.italic(text) } else { text }
}

// print_result prints the names of the columns, then one row per line, in
// columns.
fn print_result(kind Kind, result QueryResult) {
	// What is loved or listened to has no name over it, as it's only a heart
	// or a tick.
	mut rows := [
		result.columns.map(if kind.field_kind(it) in [.loved, .listened] {
			''
		} else {
			it.to_upper()
		}),
	]
	for row in result.rows {
		mut line := []string{}
		for i, cell in row {
			line << kind.shown(result.columns[i], cell)
		}
		rows << line
	}
	mut right := []int{}
	for i, column in result.columns {
		if kind.field_kind(column).is_number() {
			right << i
		}
	}
	print_table(rows, right)
}

// print_table prints rows in columns that are as wide as their widest value.
// The first row is the names of the columns.
fn print_table(rows [][]string, right_aligned []int) {
	mut widths := []int{len: rows[0].len}
	for row in rows {
		for i, cell in row {
			width := visible_length(cell)
			if width > widths[i] {
				widths[i] = width
			}
		}
	}

	for row in rows {
		mut line := ''
		for i, cell in row {
			padding := ' '.repeat(widths[i] - visible_length(cell))
			line += if i in right_aligned { padding + cell } else { cell + padding }
			line += '  '
		}
		println(line.trim_right(' '))
	}
}

// shown_name is an artist or a title as it's printed, which is "ID" in italics
// (if the terminal can show that) for one that isn't known.
fn shown_name(name string) string {
	return if name != '' { name } else { italic(unknown_name) }
}

// visible_length is how many columns of the terminal a cell takes, which is
// without the escape sequences of its style.
fn visible_length(cell string) int {
	mut plain := ''
	mut i := 0
	for i < cell.len {
		if cell[i] == 0x1b {
			end := cell.index_after('m', i) or { cell.len - 1 }
			i = end + 1
			continue
		}
		plain += cell[i..i + 1]
		i++
	}

	return utf8_str_visible_length(plain)
}

// format_duration is seconds as H:MM:SS, rounded up to the next second (but not
// for less than a thousandth of one, which is only how it was added up).
fn format_duration(seconds f64) string {
	return format_hms(math.ceil(math.round(seconds * 1000) / 1000))
}

// is_seconds is if s is a number that isn't negative, as seconds are.
fn is_seconds(s string) bool {
	return strconv.atof64(s) or { return false } >= 0
}

// all_digits is if s is only digits, and at least one.
fn all_digits(s string) bool {
	return s.len > 0 && s.bytes().all(it.is_digit())
}

// check_date is an error for a date that is not a year (2026), a month
// (2026-05) or a day (2026-05-17).
fn check_date(date string) ! {
	parts := date.split('-')
	valid := parts.len in [1, 2, 3] && parts[0].len == 4 && parts.all(all_digits(it))
		&& parts[1..].all(it.len == 2)
	if !valid {
		return error('"${date}" is not a date, use YYYY, YYYY-MM or YYYY-MM-DD')
	}
}

// quoted_names are the names of columns that are words that SQL keeps for
// itself, so they are only a name in quotes.
const quoted_names = ['grouping']

// sql_words are the names of columns of the tables that are words that SQL
// keeps for itself, so they are in quotes (see quoted_name). The views don't
// have them (such as mix_grouping and mix_date), so only grouping is quoted in
// a query (see quoted_names), which is for the queries before it was.
const sql_words = ['grouping', 'date']

// quoted_name is the name of a column as it has to be in SQL.
fn quoted_name(name string) string {
	return if name in sql_words { '"${name.to_upper()}"' } else { name }
}

// quote_names is a query with the quotes that quoted_names need, so that a
// query can have them as any other name (such as "WHERE grouping = ''").
// What is in quotes already is left as it is.
fn quote_names(query string) string {
	mut out := strings.new_builder(query.len + 16)
	mut i := 0
	for i < query.len {
		c := query[i]
		if c == `'` || c == `"` {
			// To the quote that ends it. Two of them are one that is in it,
			// which ends it and starts it again.
			mut end := i + 1
			for end < query.len && query[end] != c {
				end++
			}
			end = if end < query.len { end + 1 } else { end }
			out.write_string(query[i..end])
			i = end
		} else if c.is_letter() || c == `_` {
			mut end := i
			for end < query.len && (query[end].is_alnum() || query[end] == `_`) {
				end++
			}
			word := query[i..end]
			out.write_string(if word.to_lower() in quoted_names {
				quoted_name(word.to_lower())
			} else {
				word
			})
			i = end
		} else {
			out.write_u8(c)
			i++
		}
	}

	return out.str()
}
