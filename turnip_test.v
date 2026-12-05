module main

import net.urllib
import os
import time
import elliotchance.vsql.vsql

// new_test_db creates a database for a test, and returns where it is. remove_db
// removes it.
fn new_test_db(name string) !string {
	path := os.join_path(os.temp_dir(), 'turnip_${name}_test_${os.getpid()}.turnip')
	remove_db(path)
	init_db(path)!

	return path
}

fn remove_db(path string) {
	for file in os.glob('${path}*') or { [] } {
		os.rm(file) or {}
	}
}

// library_db is a database with a few mixes, a tracklist and listens.
fn library_db(name string) !string {
	path := new_test_db(name)!
	mut db := open_db(path)!
	defer {
		db.close()
	}
	for stmt in [
		'INSERT INTO mixes_data (path, id, title, artist, album_artist, genre, "GROUPING", "DATE", track_number, duration, size, loved, cover_id, cue_path) VALUES (\'/a.mp3\', \'1aaaaaaa\', \'Colorcast 291\', \'Sound Quelle\', \'Colorize\', \'Progressive\', \'Colorcast\', \'2026-10-15\', 291, 3361.5, 1000, FALSE, \'4039058c6f2c0cb4\', \'/a.cue\')',
		'INSERT INTO mixes_data (path, id, title, artist, genre, "GROUPING", "DATE", track_number, duration, size, loved) VALUES (\'/b.mp3\', \'1bbbbbbb\', \'Colorcast 10\', \'sound quelle\', \'progressive\', \'Colorcast\', \'2020\', 10, 60, 500, TRUE)',
		"INSERT INTO mixes_data (path, id, title, duration, size, loved) VALUES ('/c.mp3', '1ccccccc', 'It''s a mix', 7200, 30, FALSE)",
		"INSERT INTO artists_data (name, loved) VALUES ('Sound Quelle', FALSE)",
		"INSERT INTO artists_data (name, loved) VALUES ('Colorize', FALSE)",
		"INSERT INTO artists_data (name, loved) VALUES ('Nobody', FALSE)",
		"INSERT INTO genres_data (name, loved) VALUES ('Progressive', FALSE)",
		"INSERT INTO genres_data (name, loved) VALUES ('', FALSE)",
		"INSERT INTO groupings_data (name, loved) VALUES ('Colorcast', FALSE)",
		"INSERT INTO groupings_data (name, loved) VALUES ('', FALSE)",
		"INSERT INTO labels_data (name, loved) VALUES ('Colorize', FALSE)",
		"INSERT INTO tracks_data (id, artist, title, version, loved) VALUES ('31111111', 'Colorize', 'One', 'ID Remix', FALSE)",
		"INSERT INTO tracks_data (id, title, loved) VALUES ('32222222', 'Two', FALSE)",
		"INSERT INTO tracklists_data (mix_path, track_number, track_id, start_time, duration, loved) VALUES ('/a.mp3', 1, '31111111', 0, 330.4, FALSE)",
		"INSERT INTO tracklists_data (mix_path, track_number, track_id, start_time, duration, notes, loved) VALUES ('/a.mp3', 2, '32222222', 330.4, 3700, 'Tune of the Week', TRUE)",
		"INSERT INTO tracklists_data (mix_path, track_number, track_id, start_time, label, loved) VALUES ('/b.mp3', 1, '31111111', 0, 'Colorize', FALSE)",
		"INSERT INTO track_labels (track_id, label) VALUES ('31111111', 'Colorize')",
		"INSERT INTO listened (path, listened_time) VALUES ('/a.mp3', TIMESTAMP '2026-11-01 12:00:00+00:00')",
		"INSERT INTO listened (path, listened_time) VALUES ('/a.mp3', TIMESTAMP '2026-11-20 12:00:00+00:00')",
	] {
		db.query(stmt)!
	}
	set_derived(mut db)!

	return path
}

// first_column is the text of a column of every row of a query.
fn first_column(path string, query string) ![]string {
	result := run_query(path, query)!

	return result.rows.map(it[0].text)
}

fn test_kinds_are_the_tables() {
	path := new_test_db('kinds')!
	defer {
		remove_db(path)
	}
	assert kinds.map(it.name) == ['genres', 'groupings', 'artists', 'labels', 'mixes', 'tracklists',
		'tracks']
	for kind in kinds {
		// The fields of a kind are the columns of its table, so that every
		// column is described.
		mut columns := run_query(path, 'SELECT * FROM ${kind.name}')!.columns
		mut fields := kind.fields.map(it.name)
		columns.sort()
		fields.sort()
		assert fields == columns, kind.name
		assert kind.fields.all(it.description != ''), kind.name

		// The queries of the kind run, and so does its example.
		for fields_of in [kind.cli_fields, kind.app_fields] {
			assert fields_of.all(it in fields), kind.name
		}
		assert run_query(path, kind.cli_query())!.columns == kind.cli_fields
		assert run_query(path, kind.app_query())!.columns == kind.app_fields
		run_query(path, kind.example)!
		assert (kind_of(kind.name) or { panic('no kind') }).name == kind.name
	}
	assert kind_of('files') == none
	assert tracks_kind.sorted_fields().map(it.name) == ['track_added_time', 'track_artist', 'track_id',
		'track_labels', 'track_loved', 'track_modified_time', 'track_title', 'track_tracklist_count',
		'track_url_count', 'track_urls', 'track_version']
	assert tracks_kind.fields[0].name == 'track_loved'
	assert mixes_kind.cli_query() == "SELECT mix_loved, mix_id, mix_grouping, mix_track_number, mix_artist, mix_title, mix_date, mix_genre, mix_duration, mix_track_count, mix_listened_time\nFROM mixes\nORDER BY mix_grouping = '', mix_grouping, mix_date, mix_track_number, mix_title"

	// No two kinds have a field of the same name, unless it's the same field
	// of the kind that it starts with (such as mix_title of a tracklist).
	mut seen := map[string]string{}
	for kind in kinds {
		for field in kind.fields {
			of := owner(field.name) or { panic('${field.name} has no prefix') }
			if of.name != kind.name {
				assert of.fields.any(it.name == field.name), field.name
				continue
			}
			assert field.name !in seen, field.name
			seen[field.name] = kind.name
		}
	}
	assert mixes_kind.short('mix_title') == 'title' && mixes_kind.column('title') == 'mix_title'
	assert tracklists_kind.short('track_title') == 'track_title'
	assert (owner('tracklist_id') or { panic('none') }).name == 'tracklists'
	assert (owner('track_id') or { panic('none') }).name == 'tracks'

	// There is a table of addresses for every kind that has something to have
	// one.
	for name, of in url_tables {
		mut columns := [of, 'url', 'notes']
		if key := url_key(name) {
			columns << key
		}
		assert run_query(path, 'SELECT * FROM ${name}')!.columns == columns
	}
	assert url_tables.len == 6
}

fn test_command_query() {
	assert tracks_kind.command_query([]) == tracks_kind.cli_query()
	assert tracks_kind.command_query(['  ']) == tracks_kind.cli_query()
	// A query is run as it is.
	assert tracks_kind.command_query(['select', 'track_id from tracks']) == 'select track_id from tracks'
	assert tracks_kind.command_query(['WITH t AS (SELECT 1) SELECT * FROM t']) == 'WITH t AS (SELECT 1) SELECT * FROM t'
	// Anything else follows the FROM of the usual fields.
	assert tracks_kind.command_query(['WHERE loved']) == 'SELECT track_loved, track_id, track_artist, track_title, track_version, track_labels, track_tracklist_count\nFROM tracks\nWHERE loved\nORDER BY track_artist, track_title, track_version'
	assert tracks_kind.command_query(['where loved Order By id']) == 'SELECT track_loved, track_id, track_artist, track_title, track_version, track_labels, track_tracklist_count\nFROM tracks\nwhere loved Order By id'
	// The WHERE is optional, and an ORDER BY in quotes is not one.
	assert tracks_kind.command_query(['ORDER BY title']) == 'SELECT track_loved, track_id, track_artist, track_title, track_version, track_labels, track_tracklist_count\nFROM tracks\nORDER BY title'
	assert tracks_kind.command_query(["WHERE title = 'order by'"]) == "SELECT track_loved, track_id, track_artist, track_title, track_version, track_labels, track_tracklist_count\nFROM tracks\nWHERE title = 'order by'\nORDER BY track_artist, track_title, track_version"
	// Anything else is left for run_query to say that it's not a SELECT.
	assert tracks_kind.command_query(['DELETE FROM tracks']) == 'DELETE FROM tracks'

	assert is_select('select 1') && is_select(' SELECT\n1') && is_select('with a as (select 1) select 1')
	assert is_select('select') && is_select('select*from mixes')
	for query in ['', 'selection', 'delete from mixes', 'update mixes set loved = true',
		'drop table mixes', 'with_x', 'insert into mixes (path) values (1)'] {
		assert !is_select(query), query
	}
	assert sql_text("it's") == "'it''s'"
	assert equals('artist', 'Above & Beyond') == "artist = 'Above & Beyond'"
	assert equals('artist', '') == "artist = ''"
}

fn test_run_query() {
	path := library_db('query')!
	defer {
		remove_db(path)
	}
	assert first_column(path, "SELECT mix_title FROM mixes WHERE mix_artist LIKE '%Quelle%'")! == ['Colorcast 291']
	assert first_column(path, "SELECT mix_title FROM mixes WHERE LOWER(mix_artist) LIKE '%quelle%' ORDER BY mix_track_number")! == [
		'Colorcast 10',
		'Colorcast 291',
	]
	assert first_column(path, 'SELECT mix_id FROM mixes WHERE mix_loved')! == ['1bbbbbbb']
	assert first_column(path, "SELECT mix_id FROM mixes WHERE mix_date >= '2026' AND mix_duration > 3000")! == [
		'1aaaaaaa',
	]
	assert first_column(path, mixes_kind.command_query(["WHERE mix_grouping = ''"]))! == [
		'false',
	]
	// The mixes without a grouping are last.
	assert first_column(path, 'SELECT mix_id FROM mixes ORDER BY ${mixes_kind.order}')! == [
		'1bbbbbbb',
		'1aaaaaaa',
		'1ccccccc',
	]

	// The names of the columns are in lower case, without their table.
	result := run_query(path, 'SELECT track_id, track_artist, track_title, track_version, track_tracklist_count, track_loved, track_url_count, track_urls, COUNT(*) AS n FROM tracks GROUP BY track_id, track_artist, track_title, track_version, track_tracklist_count, track_url_count, track_urls, track_loved ORDER BY track_id')!
	assert result.columns == ['track_id', 'track_artist', 'track_title', 'track_version',
		'track_tracklist_count', 'track_loved', 'track_url_count', 'track_urls', 'n']
	assert result.rows[1].map(it.text) == ['32222222', '', 'Two', '', '1', 'false', '0', '', '1']
	// Nothing is NULL: what has no value is empty.
	assert result.rows[1].all(!it.null)
	assert result.index('track_title') == 2 && result.index('nothing') == -1
	assert result.text(0, 'track_title')? == 'One'
	assert result.text(0, 'nothing') == none

	// Only a query that reads is run, and one that is wrong says why.
	for query in ['', 'DELETE FROM mixes', 'UPDATE mixes SET loved = TRUE', 'DROP TABLE mixes'] {
		if _ := run_query(path, query) {
			assert false, query
		}
	}
	run_query(path, 'SELECT nothing FROM mixes') or { assert err.msg().contains('NOTHING') }
	run_query(path, 'SELECT 1 FROM mixes; DELETE FROM mixes') or { assert err.msg().contains('syntax') }
	assert first_column(path, 'SELECT COUNT(*) FROM mixes')! == ['3']
}

fn test_set_derived() {
	path := library_db('derived')!
	defer {
		remove_db(path)
	}
	row := fn [path] (query string) ![]string {
		return run_query(path, query)!.rows[0].map(it.text)
	}

	// The listens of a mix.
	assert row("SELECT mix_listened_time, mix_listened_count FROM mixes WHERE mix_id = '1aaaaaaa'")! == [
		'2026-11-20',
		'2',
	]
	assert row("SELECT mix_listened_time, mix_listened_count FROM mixes WHERE mix_id = '1bbbbbbb'")! == [
		'',
		'0',
	]

	// The case of a name is ignored, and an album artist is an artist.
	assert row("SELECT artist_mix_count, artist_track_count FROM artists WHERE artist_name = 'Sound Quelle'")! == [
		'2',
		'0',
	]
	assert row("SELECT artist_mix_count, artist_track_count FROM artists WHERE artist_name = 'Colorize'")! == [
		'1',
		'1',
	]
	assert row("SELECT artist_mix_count, artist_track_count FROM artists WHERE artist_name = 'Nobody'")! == [
		'0',
		'0',
	]
	assert row("SELECT genre_mix_count, genre_listened_count, genre_size FROM genres WHERE genre_name = 'Progressive'")! == [
		'2',
		'1',
		'1500',
	]
	// The mixes that have no genre and no grouping.
	assert row("SELECT genre_mix_count, genre_listened_count, genre_size FROM genres WHERE genre_name = ''")! == [
		'1',
		'0',
		'30',
	]
	assert row("SELECT grouping_mix_count, grouping_listened_count, grouping_track_count, grouping_earliest_date, grouping_latest_date, grouping_size, grouping_cover_id FROM groupings WHERE grouping_name = 'Colorcast'")! == [
		'2',
		'1',
		'2',
		'2020',
		'2026-10-15',
		'1500',
		'4039058c6f2c0cb4',
	]
	assert row("SELECT grouping_mix_count, grouping_track_count FROM groupings WHERE grouping_name = ''")! == [
		'1',
		'0',
	]
	// The tracks of a label are the ones that have it.
	assert row('SELECT label_track_count FROM labels')! == ['1']
	assert first_column(path, 'SELECT track_labels FROM tracks ORDER BY track_id')! == [
		'Colorize',
		'',
	]
	// A track that is in two mixes.
	assert first_column(path, 'SELECT track_tracklist_count FROM tracks ORDER BY track_id')! == [
		'2',
		'1',
	]

	// A tracklist has what its track and its mix have.
	assert row("SELECT tracklist_id, track_artist, track_title, track_version, mix_id, mix_title, mix_artist, mix_grouping, mix_date, mix_genre, mix_cover FROM tracklists WHERE mix_path = '/a.mp3' AND tracklist_track_number = 1")! == [
		'2aaaaaaa-1',
		'Colorize',
		'One',
		'ID Remix',
		'1aaaaaaa',
		'Colorcast 291',
		'Sound Quelle',
		'Colorcast',
		'2026-10-15',
		'Progressive',
		'4039058c6f2c0cb4',
	]
	assert first_column(path, "SELECT track_title FROM tracklists WHERE mix_id = '1aaaaaaa' ORDER BY tracklist_track_number")! == [
		'One',
		'Two',
	]

	// It's kept as the mixes change, and nothing is written when nothing has.
	mut db := open_db(path)!
	db.query("UPDATE mixes_data SET title = 'New' WHERE id = '1aaaaaaa'")!
	set_derived(mut db)!
	set_derived(mut db)!
	db.close()
	assert first_column(path, "SELECT mix_title FROM tracklists WHERE mix_id = '1aaaaaaa'")! == [
		'New',
		'New',
	]

	assert number_value('12').str() == '12'
	for tag in ['', 'A1', '5/12', '99999999999'] {
		assert number_value(tag).str() == '0', tag
	}
	assert cover_number('', 5).str() == '0'
	assert cover_number('4039058c6f2c0cb4', 5).str() == '5'
	assert cover_art_format('mjpeg') == 'jpeg'
	assert cover_art_format('png') == 'png'
}

fn test_shown() {
	assert mixes_kind.field_kind('mix_duration') == .duration
	assert mixes_kind.field_kind('n') == .text
	assert mixes_kind.shown('mix_duration', Cell{ text: '3361.5' }) == '0:57'
	assert mixes_kind.shown('mix_duration', Cell{ null: true }) == ''
	assert mixes_kind.shown('mix_size', Cell{ text: '133175704' }) == '127.0 MB'
	assert mixes_kind.shown('mix_loved', Cell{ text: 'true' }) == '♥'
	assert mixes_kind.shown('mix_loved', Cell{ text: 'false' }) == ''
	assert mixes_kind.shown('mix_title', Cell{ text: 'A' }) == 'A'
	assert mixes_kind.shown('n', Cell{ text: '3' }) == '3'
	assert tracklists_kind.shown('tracklist_duration', Cell{ text: '330.4' }) == '5:30'
	assert cell_text(vsql.new_boolean_value(true)) == 'true'
	assert cell_text(vsql.new_double_precision_value(3361.5)) == '3361.5'
	assert cell_text(vsql.new_double_precision_value(60)) == '60'
	assert cell_text(vsql.new_null_value(.is_varchar)) == ''
	assert cell_text(vsql.new_integer_value(12)) == '12'
	assert tracklists_kind.shown('tracklist_duration', Cell{ text: '3700' }) == '1:01:40'
	assert visible_length(tracks_kind.shown('track_artist', Cell{ null: true })) == 2
	assert tracks_kind.shown('track_artist', Cell{ null: true }).contains('ID')
	// Only a name that isn't known is shown as something when it's empty.
	assert genres_kind.shown('genre_name', Cell{}) == ''
	assert groupings_kind.shown('grouping_name', Cell{}) == ''
	assert artists_kind.shown('artist_name', Cell{}) == ''

	assert FieldKind.duration.type_name() == 'duration'
	assert FieldKind.size.type_name() == 'size'
	assert FieldKind.loved.type_name() == 'heart'
	assert FieldKind.listened.type_name() == 'tick'
	assert FieldKind.textbox.type_name() == 'textbox'
	assert mixes_kind.shown('mix_audio_modified_time', Cell{ text: '1' }) == time.unix(1).local().format_ss()
	assert mixes_kind.shown('mix_cue_modified_time', Cell{ text: '0' }) == ''
	assert mixes_kind.shown('mix_comment', Cell{ text: 'one\ntwo' }) == 'one two'
	assert FieldKind.number.is_number() && !FieldKind.date.is_number()
	assert shown_love(true) == '♥'
	assert shown_love(false) == ''
	assert love_html(true).contains('❤️')
	assert love_html(false) == ''
	assert is_true('true') && is_true('TRUE') && !is_true('false') && !is_true('')
	check_date('2026')!
	check_date('2026-05')!
	check_date('2026-05-17')!
	for date in ['', 'someday', '26', '2026-5', '2026-05-17-01'] {
		if _ := check_date(date) {
			assert false, date
		}
	}
}

fn test_views() {
	path := library_db('views')!
	defer {
		remove_db(path)
	}

	// A new database has a view of everything for each kind, and mixes is the
	// main one.
	views := find_views(path)!
	assert views.map(it.kind) == view_kinds
	assert views.map(it.name) == ['Genres', 'Groupings', 'Artists', 'Labels', 'Mixes', 'Tracklists',
		'Tracks']
	// Without a query of its own, a view lists all of them.
	assert views.map(it.query) == kinds.map('')
	assert views.filter(it.is_main).map(it.kind) == ['mixes']
	assert (main_view(views) or { panic('no view') }).kind == 'mixes'
	assert views.all(it.path() == '/views/${it.id}' && it.id.len == file_id_len
		&& it.id.starts_with(view_id_prefix))

	// A view is run by its ID.
	view_kind, view_rows := view_result(path, views[4].id)!
	assert view_kind.name == 'mixes'
	assert view_rows.columns == mixes_kind.app_fields
	assert view_rows.rows.len == 3
	assert find_view(path, views[0].id)!.name == 'Genres'
	if _ := find_view(path, 'nothing') {
		assert false
	}

	// A view is added as the last tab.
	added := add_view(path, 'mixes', ' This year ', " SELECT mix_title FROM mixes WHERE mix_date >= '2026' ")!
	assert added.name == 'This year'
	assert added.query == "SELECT mix_title FROM mixes WHERE mix_date >= '2026'"
	assert !added.is_main
	// Without a name it's the type, with a number when there is one already,
	// and without a query it's the one of the type.
	second := add_view(path, 'tracks', '', '')!
	assert second.name == 'Tracks 2'
	assert second.query == ''
	assert add_view(path, 'tracks', '', '')!.name == 'Tracks 3'
	assert find_views(path)!.map(it.name)#[-3..] == ['This year', 'Tracks 2', 'Tracks 3']
	// A name that is given can be the same as another.
	same := add_view(path, 'mixes', 'Mixes', '')!
	assert same.name == 'Mixes'
	rename_view(path, same.id, 'Tracks 2')!
	assert find_views(path)!.filter(it.name == 'Tracks 2').len == 2
	remove_view(path, same.id)!
	assert new_view_name([], 'Mixes') == 'Mixes'

	rename_view(path, added.id, ' 2026 ')!
	save_view_query(path, added.id, ' SELECT mix_id FROM mixes WHERE mix_loved ')!
	changed := find_views(path)!.filter(it.id == added.id)[0]
	assert changed.name == '2026'
	assert changed.query == 'SELECT mix_id FROM mixes WHERE mix_loved'
	if _ := rename_view(path, added.id, ' ') {
		assert false
	}
	if _ := rename_view(path, 'nothing', 'x') {
		assert false
	}
	// The query has to be one that runs.
	for query in ['loved', 'SELECT nothing FROM mixes', 'DELETE FROM mixes', 'WHERE nothing'] {
		if _ := save_view_query(path, added.id, query) {
			assert false, query
		}
	}
	if _ := save_view_query(path, 'nothing', 'SELECT mix_id FROM mixes') {
		assert false
	}
	assert find_views(path)!.filter(it.id == added.id)[0].query == 'SELECT mix_id FROM mixes WHERE mix_loved'
	for kind, query in {
		'albums': ''
		'mixes':  'SELECT nothing FROM mixes'
	} {
		if _ := add_view(path, kind, '', query) {
			assert false, kind
		}
	}

	// A link to a kind goes to the view of it that is named as it, or its first
	// view.
	assert (target_view(find_views(path)!, 'mixes') or { panic('no view') }).id == views[4].id
	first := View{
		id:   'a'
		kind: 'mixes'
		name: 'Loved'
	}
	named := View{
		id:   'b'
		kind: 'mixes'
		name: 'mixes'
	}
	other := View{
		id:   'c'
		kind: 'tracks'
		name: 'Mixes'
	}
	assert (target_view([other, first, named], 'mixes') or { panic('no view') }).id == 'b'
	assert (target_view([other, first], 'mixes') or { panic('no view') }).id == 'a'
	assert (target_view([added], 'mixes') or { panic('no view') }).id == added.id
	if _ := target_view([added], 'tracks') {
		assert false
	}
	// How many rows each view had when its query was last run, which a view
	// that was added or that was run has.
	counts := view_counts(find_views(path)!)
	assert counts[views[4].id] == 3
	assert counts[added.id] == 1
	assert counts[second.id] == 2
	// A new database has none of them, so the others are 0 until they're run.
	assert counts[views[0].id] == 0

	set_main_view(path, added.id)!
	assert find_views(path)!.filter(it.is_main).map(it.id) == [added.id]
	if _ := set_main_view(path, 'nothing') {
		assert false
	}

	// The first tab is the main one after the main one is removed.
	remove_view(path, added.id)!
	after := find_views(path)!
	assert after.len == 9
	assert after.filter(it.is_main).map(it.kind) == ['genres']
	if _ := remove_view(path, added.id) {
		assert false
	}

	// The only tab can't be removed.
	for view in after[1..] {
		remove_view(path, view.id)!
	}
	if _ := remove_view(path, after[0].id) {
		assert false
	}
	assert find_views(path)!.len == 1
}

fn test_view_page() {
	path := library_db('page')!
	defer {
		remove_db(path)
	}
	views := find_views(path)!
	tabs := Tabs{
		views: views
	}
	app := App{
		db_path: path
	}
	view := fn [views] (kind string) View {
		return views.filter(it.kind == kind)[0]
	}
	mixes := view('mixes')
	tracklists := view('tracklists')

	// The view of the mixes, with its query.
	page := app.view_page(tabs, mixes, mixes.query)
	assert page.contains('<span class="status">3 rows</span>')
	assert page.contains('>${esc(mixes.query)}</textarea>')
	assert mixes.query == ''
	assert page.contains('<pre id="shown"') && page.contains(editor_js)
	// A heart or a tick is sent in the background.
	assert page.contains(mark_js)
	// A browser sends the end of a line as two characters.
	assert query_text(' SELECT 1\r\nFROM mixes\r\n') == 'SELECT 1\nFROM mixes'
	assert page.contains('<th>mix_grouping <details class="menu column">')
	assert page.contains('<th class="number">mix_duration <details class="menu column">')
	assert !page.contains('<th>mix_id ') && !page.contains('<th>mix_cover ')
	assert page.contains('<img src="/covers/4039058c6f2c0cb4"')
	where := fn (path string, condition string) string {
		return esc(query_address(path, 'WHERE ' + condition))
	}
	artists_path := view('artists').path()
	// A value lists what has the same in this view.
	// A number isn't a link, but its arrow is (when it has one).
	assert page.contains('<td class="number">0:57</td>')
	assert page.contains('<td class="title"><a href="${where(mixes.path(), "mix_title = 'It''s a mix'")}">It&#39;s a mix</a></td>')
	// The ID of a mix is the links that change it, which go back to the view.
	assert page.contains('<a href="/edit/mixes?key=1aaaaaaa&amp;from=${urllib_escape(mixes.path())}"')
	assert !page.contains('/find')
	// The fields of the kind are described, and nothing can be reset.
	assert page.contains('<details class="menu fields">')
	assert page.contains('<td><code>mix_date</code></td><td>date</td><td><code>-set-date</code></td><td>TDRC</td>')
	assert page.contains('<td><code>mix_bit_rate</code></td><td>number</td><td></td><td></td>')
	assert !page.contains('>Reset</a>')

	// What is of another kind links to it after the value: the artist of a mix
	// to the artist.
	assert page.contains('<td><a href="${where(mixes.path(), "mix_artist = 'Sound Quelle'")}">Sound Quelle</a> <a class="jump" href="${where(artists_path, "artist_name = 'Sound Quelle'")}" title="The artists that have it">↗</a></td>')
	// The tracks of a mix link to its tracklist.
	// A count lists what has as many, and links to what it counts.
	assert page.contains('<td class="number"><a href="${where(mixes.path(), 'mix_track_count = 2')}">2</a> <a class="jump" href="${where(tracklists.path(), "mix_id = '1aaaaaaa'")}"')

	// The rows of a view are counted when it's shown.
	assert find_view(app.db_path, mixes.id)!.row_count or { -1 } == 3

	// Another query (such as from a link) can be reset, the links go back to
	// it, and the view isn't changed.
	query := 'SELECT mix_id, mix_title, COUNT(*) AS n FROM mixes WHERE mix_loved GROUP BY mix_id, mix_title'
	other := app.view_page(tabs, mixes, query)
	assert other.contains('<span class="status">1 row</span>')
	assert other.contains('<th>mix_title <details') && other.contains('<th>n <details')
	assert other.contains('<a class="clear" href="${mixes.path()}">Reset</a>')
	assert other.contains('&amp;from=${urllib_escape(query_address(mixes.path(), query))}"')
	assert other.contains('<td>1</td>')
	assert find_view(app.db_path, mixes.id)!.query == ''
	assert find_view(app.db_path, mixes.id)!.row_count or { -1 } == 3

	// A query that is run becomes the query of the view, with how many rows it
	// has, so the links go back to the view.
	run := app.run_page(tabs, mixes, query)
	assert run.contains('<span class="status">1 row</span>')
	assert !run.contains('>Reset</a>')
	assert run.contains('&amp;from=${urllib_escape(mixes.path())}"')
	assert run.contains('<a href="${mixes.path()}">Mixes <span>(1)</span></a>')
	saved := find_view(app.db_path, mixes.id)!
	assert saved.query == query
	assert saved.row_count or { -1 } == 1

	// A query that is wrong says why, and isn't kept, even when it's run.
	wrong := app.run_page(tabs, mixes, 'SELECT nothing FROM mixes')
	assert wrong.contains('<p class="problem">') && wrong.contains('NOTHING')
	assert app.run_page(tabs, mixes, 'DELETE FROM mixes').contains('a query has to be a SELECT')
	assert find_view(app.db_path, mixes.id)!.query == query
	app.run_page(tabs, mixes, '')

	// The other kinds.
	genres := app.view_page(tabs, view('genres'), view('genres').query)
	// The genre without a name is blank, and its count links to its mixes.
	assert genres.contains('<td class="title"></td>') && !genres.contains('No genre')
	assert genres.contains(where(mixes.path(), "mix_genre = ''"))
	assert genres.contains('<td class="number">1.5 KB</td>')
	groupings := app.view_page(tabs, view('groupings'), view('groupings').query)
	assert groupings.contains('">Colorcast</a> <a class="jump"')
	assert groupings.contains(where(mixes.path(), "mix_grouping = 'Colorcast'"))
	artists := app.view_page(tabs, view('artists'), view('artists').query)
	assert artists.contains(where(mixes.path(), "mix_artist = 'Colorize' OR mix_album_artist = 'Colorize'"))
	assert artists.contains(where(view('tracks').path(), "track_artist = 'Colorize'"))
	// Nothing was counted, so there is nothing to link to.
	assert artists.contains('<td class="number"><a href="${where(view('artists').path(), 'artist_track_count = 0')}">0</a></td>')
	// The ID of a track isn't shown, but it's what its mixes link with.
	tracks_page := app.view_page(tabs, view('tracks'), view('tracks').query)
	assert !tracks_page.contains('31111111</td>')
	assert tracks_page.contains(where(tracklists.path(), "track_id = '31111111'"))
	assert tracks_page.contains('<i>ID</i> Remix</a></td>')
	assert tracks_page.contains('<i>ID</i></a></td>')
	lists := app.view_page(tabs, tracklists, tracklists.query)
	assert lists.contains('<td class="number">5:30</td>') && lists.contains('">Tune of the Week</a></td>')
	assert lists.contains('<span class="status">3 rows</span>')
	// A track of a tracklist has the name of its mix, which lists the tracklist
	// of the mix, and links to the mix. The ID of the mix isn't shown.
	assert lists.contains('<td class="title"><a href="${where(tracklists.path(), "mix_id = '1aaaaaaa'")}">Colorcast 291</a> <a class="jump" href="${where(mixes.path(), "mix_id = '1aaaaaaa'")}" title="The mixes that have it">↗</a></td>')
	assert !lists.contains('<th>mix_id</th>') && !lists.contains('>Mix</a>')
	// What a track of a tracklist has of its track links to the track, and
	// its artist to the artist too.
	assert lists.contains(where(view('tracks').path(), "track_title = 'One'"))
	assert lists.contains(where(artists_path, "artist_name = 'Colorize'"))
	// An empty value isn't a link, but a name that isn't known is.
	// (Only the menu of its column lists what is empty.)
	assert !lists.contains('<a href="${where(tracklists.path(), "track_version = ''")}"')
	assert tracks_page.contains(where(view('tracks').path(), "track_artist = ''"))

	// Without a view of a kind there is nothing to link to it.
	alone := Tabs{
		views: [view('artists')]
	}
	assert !app.view_page(alone, view('artists'), view('artists').query).contains('class="jump"')
	assert alone.mix_address('1aaaaaaa') == none
	assert tabs.mix_address('1aaaaaaa')? == query_address(mixes.path(), 'WHERE ' + "mix_id = '1aaaaaaa'")
}

fn test_search_terms() {
	assert search_terms({
		'artist': 'Sound Quelle'
		'title':  'Colorcast 291'
	}) == 'Sound Quelle Colorcast 291'
	assert search_terms({
		'title': 'Colorcast 291'
	}) == 'Colorcast 291'
}

fn test_take_set_args() {
	rest, sets := take_set_args(['turnip', 'mixes', 'WHERE loved', '-set-loved=true', '--db', 'x.turnip',
		'--set-Loved=', '-x', '---set-loved=1', 'set-loved=1'])!
	assert rest == ['turnip', 'mixes', 'WHERE loved', '--db', 'x.turnip', '-x', '---set-loved=1',
		'set-loved=1']
	assert sets == [SetArg{'loved', 'true'}, SetArg{'loved', ''}]
	for arg in ['-set-loved', '--set-=true', '-set-'] {
		if _, _ := take_set_args([arg]) {
			assert false, arg
		}
	}
	// A dash is the same as an underscore.
	_, dashed := take_set_args(['-set-track-total=12', '--set-date=2026'])!
	assert dashed == [SetArg{'track_total', '12'}, SetArg{'date', '2026'}]
}

fn test_set_mixes() {
	path := library_db('set')!
	defer {
		remove_db(path)
	}
	loved := 'SELECT mix_id FROM mixes WHERE mix_loved ORDER BY mix_id'

	// Only the mixes with the IDs are changed, and nothing else of them.
	set_mixes(path, ['1aaaaaaa'], [SetArg{'loved', 'true'}])!
	assert first_column(path, loved)! == ['1aaaaaaa', '1bbbbbbb']
	assert first_column(path, 'SELECT mix_title FROM mixes ORDER BY mix_id')! == [
		'Colorcast 291',
		'Colorcast 10',
		"It's a mix",
	]

	// The last of the same field is the one that is set.
	all := result_keys(run_query(path, 'SELECT mix_title, mix_id FROM mixes ORDER BY mix_id')!, 'mix_id')!
	assert all == ['1aaaaaaa', '1bbbbbbb', '1ccccccc']
	set_mixes(path, all, [SetArg{'loved', 'yes'}, SetArg{'loved', 'FALSE'}])!
	assert first_column(path, loved)! == []

	// Progress is told after each mix.
	mut done := &[]string{}
	set_mixes(path, all, [SetArg{'loved', 'false'}],
		progress: fn [mut done] (n int, total int) {
			done << '${n}/${total}'
		}
	)!
	assert *done == ['1/3', '2/3', '3/3']

	// Nothing is changed when any of the fields is wrong.
	for set in [SetArg{'duration', 'x'}, SetArg{'nothing', 'x'}, SetArg{'loved', 'maybe'},
		SetArg{'loved', ''}, SetArg{'date', 'someday'}, SetArg{'content_group', 'x'},
		SetArg{'listened', 'false'}] {
		if _ := set_mixes(path, all, [SetArg{'loved', 'true'}, set]) {
			assert false, set.field
		}
	}
	assert first_column(path, loved)! == []
	set_mixes(path, [], [SetArg{'loved', 'true'}])!
	assert first_column(path, loved)! == []

	// A listen is added each time, and it's counted where the listens are.
	listens := "SELECT mix_listened, mix_listened_count FROM mixes WHERE mix_id = '1bbbbbbb'"
	assert run_query(path, listens)!.rows[0].map(it.text) == ['false', '0']
	assert run_query(path, "SELECT genre_listened_count FROM genres WHERE genre_name = 'Progressive'")!.rows[0][0].text == '1'
	set_mixes(path, ['1bbbbbbb'], [SetArg{'listened', 'true'}])!
	assert run_query(path, listens)!.rows[0].map(it.text) == ['true', '1']
	set_mixes(path, ['1bbbbbbb'], [SetArg{'listened', 'yes'}])!
	assert run_query(path, listens)!.rows[0].map(it.text) == ['true', '2']
	assert run_query(path, "SELECT genre_listened_count FROM genres WHERE genre_name = 'Progressive'")!.rows[0][0].text == '2'
	assert first_column(path, 'SELECT mix_id FROM mixes WHERE mix_listened ORDER BY mix_id')! == [
		'1aaaaaaa',
		'1bbbbbbb',
	]
	assert mixes_kind.shown('mix_listened', Cell{ text: 'true' }) == '✓'
	assert mixes_kind.shown('mix_listened', Cell{ text: 'false' }) == ''

	// A query has to have the IDs to set fields of what it lists.
	if _ := result_keys(run_query(path, 'SELECT mix_title FROM mixes')!, 'mix_id') {
		assert false
	}
	// The mixes that were set, in their order.
	shown := rows_with_keys(run_query(path, mixes_kind.cli_query())!, 'mix_id', [
		'1ccccccc',
		'1aaaaaaa',
	])
	assert shown.rows.map(it[1].text) == ['1ccccccc', '1aaaaaaa']
}

fn test_set_love_of_every_kind() {
	path := library_db('loved')!
	defer {
		remove_db(path)
	}
	assert kinds.map(it.key) == ['genre_name', 'grouping_name', 'artist_name', 'label_name', 'mix_id',
		'tracklist_id', 'track_id']
	for kind in kinds {
		// A query of the kind has the key of its rows, in the app as well, so
		// that the heart can set it.
		assert kind.key in kind.cli_fields && kind.key in kind.app_fields, kind.name
		assert 'loved' in kind.set_fields()
		keys := result_keys(run_query(path, kind.cli_query())!, kind.key)!
		assert keys.len > 0, kind.name
		loved := 'SELECT ${kind.key} FROM ${kind.name} WHERE ${kind.column('loved')}'
		before := first_column(path, loved)!
		set_kind(path, kind, [keys[0]], [SetArg{'loved', 'true'}])!
		assert keys[0] in first_column(path, loved)!, kind.name
		set_kind(path, kind, [keys[0]], [SetArg{'loved', 'true'}, SetArg{'loved', 'false'}])!
		assert keys[0] !in first_column(path, loved)!, kind.name
		assert first_column(path, loved)!.len <= before.len
		set_kind(path, kind, keys, [])!
		if kind.name in ['tracks', 'tracklists'] {
			assert kind.set_fields() == if kind.name == 'tracks' {
				['loved', 'labels', 'urls']
			} else {
				['loved']
			}
			if _ := set_kind(path, kind, keys, [SetArg{'notes', 'x'}]) {
				assert false, kind.name
			}
		}
		if kind.name != 'mixes' {
			if _ := set_kind(path, kind, keys, [SetArg{'mix_count', '1'}]) {
				assert false, kind.name
			}
		}
	}
	// The one with an empty name is what has none.
	assert set_command(default_db_path, genres_kind, '', [SetArg{'loved', 'true'}]) == [
		'genres',
		"WHERE genre_name = ''",
		'-set-loved=true',
	]
	set_kind(path, genres_kind, [''], [SetArg{'loved', 'true'}])!
	assert first_column(path, 'SELECT genre_name FROM genres WHERE genre_loved')! == ['']
	// The key of a row of the tracklists is of its mix and its number, and one
	// that isn't of a row is nothing.
	set_kind(path, tracklists_kind, ['2aaaaaaa-2', '2zzzzzzz-1', '2aaaaaaa-9', 'nothing'],
		[SetArg{'loved', 'false'}])!
	assert first_column(path, 'SELECT tracklist_id FROM tracklists WHERE tracklist_loved ORDER BY tracklist_id')! == []
	set_kind(path, tracklists_kind, ['2aaaaaaa-2'], [SetArg{'loved', 'true'}])!
	assert first_column(path, 'SELECT tracklist_id FROM tracklists WHERE tracklist_loved')! == ['2aaaaaaa-2']

	// The heart of a row sets it, and goes back to the view.
	views := find_views(path)!
	artists := views.filter(it.kind == 'artists')[0]
	page := App{
		db_path: path
	}.view_page(Tabs{ views: views }, artists, artists.query)
	assert page.contains('<form method="post" action="/loved"><input type="hidden" name="kind" value="artists"><input type="hidden" name="key" value="Nobody"><input type="hidden" name="from" value="${artists.path()}"><button class="heart" type="submit" name="loved" value="true"')
	assert love_button(tracks_kind, '31111111', true, '/views/x').contains('name="loved" value="false"')
	// Without the key of the rows it's only a heart.
	other := App{
		db_path: path
	}.view_page(Tabs{ views: views }, artists, 'SELECT artist_loved FROM artists')
	assert !other.contains('action="/loved"')
}

fn test_urls() {
	path := library_db('urls')!
	defer {
		remove_db(path)
	}
	mut db := open_db(path)!
	for stmt in [
		"INSERT INTO mix_urls (mix_id, url) VALUES ('1aaaaaaa', 'https://example.com/b')",
		"INSERT INTO mix_urls (mix_id, url, notes) VALUES ('1aaaaaaa', 'https://example.com/a', 'First')",
		"INSERT INTO track_urls (track_id, url) VALUES ('31111111', 'https://example.com/track')",
		"INSERT INTO artist_urls (artist, url) VALUES ('sound quelle', 'https://example.com/artist')",
		'INSERT INTO grouping_urls ("GROUPING", url) VALUES (\'Colorcast\', \'https://example.com/show\')',
		"INSERT INTO genre_urls (genre, url) VALUES ('Progressive', 'https://example.com/genre')",
		"INSERT INTO label_urls (label, url) VALUES ('Colorize', 'https://example.com/label')",
	] {
		db.query(stmt)!
	}
	set_derived(mut db)!
	db.close()

	urls := fn [path] (query string) ![]string {
		return run_query(path, query)!.rows[0].map(it.text)
	}
	// One per line, in their order.
	assert urls("SELECT mix_url_count, mix_urls FROM mixes WHERE mix_id = '1aaaaaaa'")! == [
		'2',
		'https://example.com/a\nhttps://example.com/b',
	]
	assert urls("SELECT mix_url_count, mix_urls FROM mixes WHERE mix_id = '1bbbbbbb'")! == [
		'0',
		'',
	]
	assert urls("SELECT track_url_count, track_urls FROM tracks WHERE track_id = '31111111'")! == [
		'1',
		'https://example.com/track',
	]
	// The case of a name is ignored.
	assert urls("SELECT artist_url_count, artist_urls FROM artists WHERE artist_name = 'Sound Quelle'")! == [
		'1',
		'https://example.com/artist',
	]
	assert urls("SELECT grouping_url_count, grouping_urls FROM groupings WHERE grouping_name = 'Colorcast'")! == [
		'1',
		'https://example.com/show',
	]
	assert urls("SELECT genre_url_count, genre_urls FROM genres WHERE genre_name = 'Progressive'")! == [
		'1',
		'https://example.com/genre',
	]
	assert urls('SELECT label_url_count, label_urls FROM labels')! == ['1', 'https://example.com/label']
	// A track in a tracklist has the addresses of the track.
	assert first_column(path, "SELECT track_url_count FROM tracklists WHERE track_id = '31111111'")! == [
		'1',
		'1',
	]
	assert first_column(path, 'SELECT mix_id FROM mixes WHERE mix_url_count > 0')! == ['1aaaaaaa']

	// A command shows them on one line, and the app as a link on each line.
	assert mixes_kind.shown('mix_urls', Cell{ text: 'https://a\nhttps://b' }) == 'https://a https://b'
	assert url_html('https://example.com/?a=1&b=2') == '<a href="https://example.com/?a=1&amp;b=2" target="_blank" rel="noopener">https://example.com/?a=1&amp;b=2</a>'
	assert url_html('javascript:alert(1)') == 'javascript:alert(1)'
	views := find_views(path)!
	mixes := views.filter(it.kind == 'mixes')[0]
	page := App{
		db_path: path
	}.view_page(Tabs{ views: views }, mixes, mixes.query)
	assert page.contains('<td class="urls"><a href="https://example.com/a" target="_blank" rel="noopener">https://example.com/a</a><br><a href="https://example.com/b"')
	assert page.contains('<td class="urls"></td>')
	for kind in kinds {
		// What a tracklist has is the addresses of its track.
		of := if kind.name == 'tracklists' { tracks_kind } else { kind }
		assert of.column('urls') in kind.app_fields && of.column('urls') !in kind.cli_fields, kind.name
		assert kind.field_kind(of.column('urls')) == .urls
		assert kind.field_kind(of.column('url_count')) == .number
	}
}

fn test_set_command() {
	assert set_command(default_db_path, mixes_kind, '1f7a601a', []) == ['mixes',
		"WHERE mix_id = '1f7a601a'"]
	args := set_command('/tmp/my mixes.turnip', mixes_kind, '1f7a601a', [
		SetArg{'loved', 'true'},
		SetArg{'title', 'Group Therapy 698 !'},
	])
	assert args == ['mixes', '--db', '/tmp/my mixes.turnip', "WHERE mix_id = '1f7a601a'",
		'-set-loved=true', '-set-title=Group Therapy 698 !']
	assert shown_command(args) == 'turnip mixes --db \'/tmp/my mixes.turnip\' "WHERE mix_id = \'1f7a601a\'" -set-loved=true -set-title=\'Group Therapy 698 !\''
	assert shown_command(set_command(default_db_path, mixes_kind, 'abc', [SetArg{'title', ''}])) == 'turnip mixes "WHERE mix_id = \'abc\'" -set-title=\'\''

	// The command is the arguments again, after a shell and take_set_args.
	rest, sets := take_set_args(args)!
	assert rest == ['mixes', '--db', '/tmp/my mixes.turnip', "WHERE mix_id = '1f7a601a'"]
	assert sets == [SetArg{'loved', 'true'}, SetArg{'title', 'Group Therapy 698 !'}]
	assert mixes_kind.command_query(rest[3..]).contains("FROM mixes\nWHERE mix_id = '1f7a601a'\nORDER BY")
}

fn test_shell_quote() {
	assert shell_quote('1f7a601a') == '1f7a601a'
	assert shell_quote('a/b-c_d.e,f@g%h+i=j') == 'a/b-c_d.e,f@g%h+i=j'
	assert shell_quote('') == "''"
	assert shell_quote('two words') == "'two words'"
	assert shell_quote('$(rm) `x` "y" !') == '\'$(rm) `x` "y" !\''
	// Double quotes for a single quote, unless a shell would change what is in
	// them.
	assert shell_quote("it's") == '"it\'s"'
	assert shell_quote("it's $5") == "'it'\\''s $5'"
	assert shell_quote('été') == "'été'"
}

fn test_edit_fields() {
	// Every field that can be set can be edited (but a tick), in the order of
	// the fields table: the tags of the file and then what the database has.
	registry := mixes_kind.registry()
	mut edited := id3_fields.clone()
	edited << ['loved', 'name', 'episode', 'location', 'tracklist', 'urls']
	assert edit_fields(registry).map(it.short_name()) == edited
	assert edit_fields(registry).map(it.column_name) == edited.map('mix_' + it)
	assert edit_fields(registry).filter(it.type_name == 'heart').map(it.column_name) == ['mix_loved']
	assert edit_fields(registry).filter(it.column_name == 'mix_track_total')[0].label() == 'Track total'
	assert edit_fields(groupings_kind.registry()).map(it.column_name) == [
		'grouping_name',
		'grouping_loved',
		'grouping_notes',
		'grouping_urls',
	]
	assert edit_fields(tracks_kind.registry()).map(it.column_name) == ['track_loved', 'track_labels',
		'track_urls']
	// What a tracklist has of its track or its mix can't be set from it.
	assert edit_fields(tracklists_kind.registry()).map(it.column_name) == ['tracklist_loved']
	// The fields of the audio file are the ones that are not only in the
	// database, and they are all fields of a mix with the same names.
	assert mix_set_fields.filter(it !in id3_fields) == ['loved', 'listened', 'name', 'episode',
		'location', 'tracklist', 'urls']
	assert mix_set_fields.all(mixes_kind.field_kind(mixes_kind.column(it)) != .id)
	assert mix_set_fields.all(mixes_kind.column(it) in mixes_kind.fields.map(it.name))
	for field in ['album_artist', 'grouping', 'date'] {
		assert field in id3_fields, field
	}

	// The groups are in the order of their first field, and every field is in
	// one with a number of its own.
	groups := field_groups(registry)
	assert groups.map(it[0].group_name) == ['Audio file', 'Database only', 'Tracklist', 'Cue sheet',
		'About the mix']
	assert groups[0].map(it.short_name()) == id3_fields
	assert groups[1].map(it.short_name()) == ['loved', 'listened', 'name', 'episode', 'location']
	assert groups[3].map(it.short_name()) == ['urls']
	assert edit_fields(tracks_kind.registry()).map(it.group_name) == ['Database only', 'Cue sheets',
		'Cue sheets']
	assert groups[2].map(it.short_name()) == ['tracklist']
	assert groups[4][0].short_name() == 'id'
	for kind in kinds {
		mut numbers := kind.registry().map(it.order_number)
		numbers.sort()
		assert numbers == []int{len: kind.fields.len, init: index + 1}, kind.name
		assert kind.registry().all(it.group_name != '')
	}
	assert field_groups(artists_kind.registry()).map(it[0].group_name) == [
		'Audio files',
		'Database only',
		'About the artist',
	]
	assert field_groups(tracks_kind.registry()).map(it[0].group_name) == [
		'Database only',
		'Cue sheets',
		'About the track',
	]

	// The element of the form is from the type.
	by_name := fn (kind Kind, name string) FieldRow {
		return kind.registry().filter(it.short_name() == name)[0]
	}
	mix := {
		'mix_title':   'Colorcast 291'
		'mix_comment': 'A comment'
		'mix_loved':   'true'
	}
	loved := by_name(mixes_kind, 'loved')
	assert edit_value(mix, loved) == 'true'
	assert edit_value({
		'mix_loved': 'false'
	}, loved) == 'false'
	assert edit_value(mix, by_name(mixes_kind, 'title')) == 'Colorcast 291'
	assert edit_value(mix, by_name(mixes_kind, 'album')) == ''
	assert edit_input(loved, 'true', false).starts_with('<select name="loved">')
	assert edit_input(loved, 'true', false).contains('<option value="true" selected>')
	assert edit_input(by_name(mixes_kind, 'comment'), 'a <b>\nc', true) == '<textarea name="comment" rows="3" autocomplete="off" disabled>a &lt;b&gt;\nc</textarea>'
	assert edit_input(by_name(mixes_kind, 'title'), "It's", false) == '<input type="text" name="title" value="It&#39;s" autocomplete="off">'
	assert edit_input(by_name(mixes_kind, 'date'), '2026', false).contains('placeholder="YYYY')
	assert edit_input(by_name(groupings_kind, 'notes'), '', false).starts_with('<textarea name="notes"')
	// The script of the edit page quotes the same as shell_quote.
	assert edit_js.contains('/^[A-Za-z0-9_@%+=:,.\\/-]+$/')
	assert edit_address(genres_kind, 'Drum & Bass', '/views/abc') == '/edit/genres?key=Drum+%26+Bass&from=%2Fviews%2Fabc'
}

fn test_progress() {
	// The bar, how many and the percent, and how long the rest will take.
	line := progress_line('Updating', 3, 15, 6 * time.second)
	assert line == 'Updating [█████░░░░░░░░░░░░░░░░░░░] 3/15 20% 0:24 left'
	// Before any is done there is no time, and when all are it's how long it
	// took.
	assert progress_line('Updating', 0, 4, 0) == 'Updating [░░░░░░░░░░░░░░░░░░░░░░░░] 0/4 0%'
	assert progress_line('Updating', 4, 4, 65 * time.second) == 'Updating [████████████████████████] 4/4 100% 1:05'
	assert short_duration(3725 * time.second) == '1:02:05'

	// The app decodes them.
	decoded := decode_progress(line) or { panic('not decoded') }
	assert decoded == ProgressLine{'Updating', 3, 15, '0:24 left'}
	assert decoded.text() == 'Updating 3 of 15, 0:24 left'
	first := decode_progress(progress_line('Updating', 0, 4, 0)) or { panic('not decoded') }
	assert first.text() == 'Updating 0 of 4'
	// Anything else is what the command printed.
	for other in ['', 'Updating 3/15', '3 mixes changed', 'Name [x] 1/2 50%', 'Updating [██] 1/2',
		'Updating [██] a/2 50%', '[1/3] added /a.mp3'] {
		if _ := decode_progress(other) {
			assert false, other
		}
	}
}

fn test_saved_address() {
	views := [View{
		id:   '5aaaaaaa'
		kind: 'mixes'
		name: 'Mixes'
	}]
	tabs := Tabs{
		views: views
	}
	one := EditTarget{
		key: '1aaaaaaa'
	}
	bulk := EditTarget{
		query: 'WHERE mix_loved'
	}
	// Back to the view it came from, and only a view.
	assert saved_address(tabs, mixes_kind, bulk, '/views/5aaaaaaa?q=x') == '/views/5aaaaaaa?q=x'
	assert saved_address(tabs, mixes_kind, bulk, 'https://example.com') == '/'
	// A mix goes to its page.
	assert saved_address(tabs, mixes_kind, one, '') == tabs.mix_address('1aaaaaaa') or { '' }
	assert saved_address(tabs, artists_kind, one, '') == '/'

	// What is in a script can't end it.
	assert js_string('a "b"\n</script>') == '"a \\"b\\"\\n<\\/script>"'
}

fn test_edit_page() {
	path := library_db('edit')!
	defer {
		remove_db(path)
	}
	app := App{
		db_path: path
	}
	tabs := Tabs{
		views: find_views(path)!
	}

	// A mix: its fields in their groups, with what it has now.
	mix := app.edit_page(tabs, mixes_kind, EditTarget{ key: '1aaaaaaa' }, '/views/abc', map[string]string{},
		'')
	assert mix.status == '200 OK'
	assert mix.body.contains('<legend>Audio file</legend>')
	assert mix.body.contains('<legend>Database only</legend>')
	assert mix.body.contains('<legend>About the mix</legend>')
	assert mix.body.contains('<form id="edit" method="post" action="/edit/mixes">')
	assert mix.body.contains('<input type="hidden" name="key" value="1aaaaaaa">')
	assert mix.body.contains('<input type="text" name="title" value="Colorcast 291" autocomplete="off" disabled>')
	assert mix.body.contains('<textarea name="comment"')
	assert mix.body.contains('WHERE mix_id = &#39;1aaaaaaa&#39;')
	assert !mix.body.contains('name="listened"')
	assert mix.body.index('name="grouping"') or { -1 } < mix.body.index('name="loved"') or { -1 }
	// What can't be set is what it is.
	assert mix.body.contains('<span class="value">/a.mp3</span>')
	// Without the address of the app there is no bookmark to send a tracklist.
	assert !mix.body.contains('1001Tracklists')
	with_address := Tabs{
		views:   tabs.views
		address: '127.0.0.1:8080'
	}
	found := app.edit_page(with_address, mixes_kind, EditTarget{ key: '1aaaaaaa' }, '/views/abc',
		{
			'title': 'Sound Quelle - Colorcast 291'
		}, '')
	assert found.body.contains('<legend>1001Tracklists</legend>')
	// It has what the field is now, to show a value that changes it.
	assert found.body.contains('<input type="checkbox" name="set-title" data-field="title" data-now="Colorcast 291" checked>')
	assert found.body.contains('<input type="text" name="title" value="Sound Quelle - Colorcast 291" autocomplete="off">')

	// A grouping is edited by its name, which is of the files of its mixes.
	grouping := app.edit_page(tabs, groupings_kind, EditTarget{ key: 'Colorcast' }, '', {
		'notes': 'New'
	}, 'It went wrong')
	assert grouping.status == '400 Bad Request'
	assert grouping.body.contains('<h2>Colorcast</h2>')
	assert grouping.body.contains('<legend>Audio files</legend>')
	assert grouping.body.contains('<input type="text" name="name" value="Colorcast" autocomplete="off" disabled>')
	assert grouping.body.contains('<textarea name="notes" rows="3" autocomplete="off">New</textarea>')
	assert grouping.body.contains('It went wrong')
	assert grouping.body.contains('WHERE grouping_name = &#39;Colorcast&#39;')
	// The one without a name, and a track, which has nothing of the files.
	assert app.edit_page(tabs, genres_kind, EditTarget{ key: '' }, '', map[string]string{}, '').body.contains('<h2></h2>')
	track := app.edit_page(tabs, tracks_kind, EditTarget{ key: '31111111' }, '', map[string]string{}, '')
	assert track.body.contains('<legend>Database only</legend>')
	assert !track.body.contains('<legend>Audio file')
	assert app.edit_page(tabs, artists_kind, EditTarget{ key: 'Nobody' }, '', map[string]string{},
		'').body.contains('<fieldset class="organize">')

	// What writes files can move them after, which can't be checked until
	// there is a root directory, and then is at first.
	assert !track.body.contains('<fieldset class="organize">')
	assert mix.body.contains('<input type="checkbox" name="organize" id="organize" disabled>')
	assert mix.body.contains('Set it in the <a href="/settings">settings</a>.')
	update_settings(path, [SetArg{'root_dir', '/Mixes'}])!
	organized := app.edit_page(tabs, mixes_kind, EditTarget{ key: '1aaaaaaa' }, '', map[string]string{},
		'')
	assert organized.body.contains('<input type="checkbox" name="organize" id="organize" checked>')
	assert app.edit_page(tabs, mixes_kind, EditTarget{ key: '1aaaaaaa' }, '', map[string]string{},
		'',
		organize_off: true
	).body.contains('<input type="checkbox" name="organize" id="organize">')
	assert organized.body.contains('text += " --organize"')
	assert edit_command(default_db_path, mixes_kind, EditTarget{ key: 'a' }, [SetArg{'genre', 'x'}],
		organize: true
	) == ['mixes', "WHERE mix_id = 'a'", '-set-genre=x', '--organize']
	update_settings(path, [SetArg{'root_dir', ''}])!
	assert app.edit_page(tabs, artists_kind, EditTarget{ key: 'Not an artist' }, '', map[string]string{}, '').status == '404 Not Found'

	// A bulk edit is of what the query lists, with what they all have.
	bulk_query := "SELECT mix_id, mix_title FROM mixes\nWHERE mix_grouping = 'Colorcast'"
	bulk := app.edit_page(tabs, mixes_kind, EditTarget{ query: bulk_query }, '/views/abc',
		map[string]string{}, '')
	assert bulk.status == '200 OK'
	assert bulk.body.contains('<h2>2 mixes</h2>')
	assert bulk.body.contains('<input type="hidden" name="q" value="SELECT mix_id, mix_title FROM mixes\nWHERE mix_grouping = &#39;Colorcast&#39;">')
	assert bulk.body.contains('<input type="text" name="grouping" value="Colorcast" autocomplete="off" disabled>')
	assert bulk.body.contains('<input type="text" name="title" value="" autocomplete="off" disabled>')
	assert bulk.body.contains('<i>2 different</i>')
	assert !bulk.body.contains('1001Tracklists')
	assert !bulk.body.contains('/a.mp3')
	assert shown_command(edit_command(default_db_path, mixes_kind, EditTarget{ query: bulk_query },
		[SetArg{'genre', 'Trance'}])) == 'turnip mixes "SELECT mix_id, mix_title FROM mixes\nWHERE mix_grouping = \'Colorcast\'" -set-genre=Trance'
	assert find_rows(path, mixes_kind, EditTarget{ query: 'WHERE mix_loved' })!.map(it['mix_id']) == [
		'1bbbbbbb',
	]
	assert app.edit_page(tabs, mixes_kind, EditTarget{ query: 'SELECT mix_title FROM mixes' }, '',
		map[string]string{}, '').body.contains('has to select the mix_id')
	assert app.edit_page(tabs, mixes_kind, EditTarget{ query: "WHERE mix_title = 'x'" }, '',
		map[string]string{}, '').body.contains('the query lists no mixes')
	assert app.edit_page(tabs, groupings_kind, EditTarget{ query: 'SELECT grouping_name FROM groupings' },
		'', map[string]string{}, '').body.contains('<h2>2 groupings</h2>')

	for id in ['', '1ddddddd', "a' OR 'a' = 'a", 'nothing'] {
		if _ := find_mix(path, id) {
			assert false, id
		}
		if _ := find_row(path, mixes_kind, id) {
			assert false, id
		}
	}
	assert find_row(path, mixes_kind, '1aaaaaaa')!['mix_title'] == 'Colorcast 291'
	assert find_row(path, genres_kind, '')!['genre_name'] == ''
}

// urllib_escape is how an address is in the query of another address.
fn urllib_escape(s string) string {
	return urllib.query_escape(s)
}

fn test_track_name() {
	assert track_name('7 Baltic & Ledo', 'Taurus (Frank Dueffel Remix)') == TrackName{
		artist:  '7 Baltic & Ledo'
		title:   'Taurus'
		version: 'Frank Dueffel Remix'
	}
	// As a title of a tracklist: the version, the label and the comment.
	assert track_name('Accadia', 'Blind Visions (Neptune Project Remix) [Symphony] {Tune of the Week}') == TrackName{
		artist:  'Accadia'
		title:   'Blind Visions'
		version: 'Neptune Project Remix'
		label:   'Symphony'
		notes:   'Tune of the Week'
	}
	assert track_name('A', 'B {C}') == TrackName{
		artist: 'A'
		title:  'B'
		notes:  'C'
	}
	assert track_name('A', 'B (V\\)) [L]').version == 'V)'
	// Only the last parentheses are the version.
	assert track_name('Alex', 'Antara (The Circle) (Dub Mix)') == TrackName{
		artist:  'Alex'
		title:   'Antara (The Circle)'
		version: 'Dub Mix'
	}
	assert track_name('A', 'B (C (D) Remix)').version == 'C (D) Remix'
	assert track_name('A', 'Never Enough') == TrackName{
		artist: 'A'
		title:  'Never Enough'
	}
	// These are not a version.
	assert track_name('A', '(Untitled)').title == '(Untitled)'
	assert track_name('A', 'Part (One) of Two').title == 'Part (One) of Two'
	assert track_name('A', 'Broken) Title').title == 'Broken) Title'
	assert track_name('A', 'Empty ()').version == ''

	// They are only at the end, in their order.
	assert track_name('A', '[Live] Title [Promo] (Remix)') == TrackName{
		artist:  'A'
		title:   '[Live] Title [Promo]'
		version: 'Remix'
	}
	assert track_name('A', 'Not [closed').title == 'Not [closed'
	assert track_name('A', 'Not closed]').title == 'Not closed]'

	// The variations of a version in cue sheets.
	for title, want in {
		// Versions after each other are one.
		'Vampire (Eximinds Remix) (Intro Edit)':                                              [
			'Vampire',
			'Eximinds Remix (Intro Edit)',
			'',
			'',
		]
		'Belong (Sasha Involver Remix) (Soundprank Bootleg)':                                 [
			'Belong',
			'Sasha Involver Remix (Soundprank Bootleg)',
			'',
			'',
		]
		'Godless (Protoculture Remix) (Edit)':                                                [
			'Godless',
			'Protoculture Remix (Edit)',
			'',
			'',
		]
		'Yeah Yeah (D. Ramirez Mix)(Markus Schulz Rework)':                                   [
			'Yeah Yeah',
			'D. Ramirez Mix (Markus Schulz Rework)',
			'',
			'',
		]
		// What isn't a version after one is a note.
		'Treasure (Kyau & Albert Remix) (Taken from Anjunabeats vol. 12)':                    [
			'Treasure',
			'Kyau & Albert Remix',
			'',
			'Taken from Anjunabeats vol. 12',
		]
		'3rd Earth (Original Mix)(Tune of The Week)':                                         [
			'3rd Earth',
			'Original Mix',
			'',
			'Tune of The Week',
		]
		'A (B Remix) (C) {D}':                                                                [
			'A',
			'B Remix',
			'',
			'D',
		]
		// A mashup has only the last.
		"Illuminate (Aurosonic Remix) vs. Salida Del Sol (York's Album Mix) (Allion Mashup)": [
			"Illuminate (Aurosonic Remix) vs. Salida Del Sol (York's Album Mix)",
			'Allion Mashup',
			'',
			'',
		]
		// Who is featured is of the title.
		'Dreams (Feat.Lanie Gardner)':                                                        [
			'Dreams (Feat.Lanie Gardner)',
			'',
			'',
			'',
		]
		'Diamonds (ft. Solomon Grey)':                                                        [
			'Diamonds (ft. Solomon Grey)',
			'',
			'',
			'',
		]
		'Fortress (Feat. Joni Fatora) (Seven Lions Roots Mix)':                               [
			'Fortress (Feat. Joni Fatora)',
			'Seven Lions Roots Mix',
			'',
			'',
		]
		// In square brackets, except a label in capitals and a guest mix.
		"Shush [Alex O'Rion Deep Dub Mix]":                                                   [
			'Shush',
			"Alex O'Rion Deep Dub Mix",
			'',
			'',
		]
		'Inu [Extended Mix]':                                                                 [
			'Inu',
			'Extended Mix',
			'',
			'',
		]
		'Song [REPRISE]':                                                                     [
			'Song',
			'',
			'REPRISE',
			'',
		]
		'Luma [GUEST MIX]':                                                                   [
			'Luma',
			'',
			'GUEST MIX',
			'',
		]
		'Intro [Fatum Guest Mix]':                                                            [
			'Intro',
			'',
			'Fatum Guest Mix',
			'',
		]
		'Song (A Remix) [B Remix]':                                                           [
			'Song',
			'A Remix',
			'B Remix',
			'',
		]
		// Parentheses that aren't closed.
		'Scorchio (Rolo Green & Jay Stephens Remix':                                          [
			'Scorchio',
			'Rolo Green & Jay Stephens Remix',
			'',
			'',
		]
		'This Is What It Feels Like (Armin van Buuren 2023 Remix [FUTURE FAVORITE]':          [
			'This Is What It Feels Like',
			'Armin van Buuren 2023 Remix',
			'FUTURE FAVORITE',
			'',
		]
		'Not (closed':                                                                        [
			'Not (closed',
			'',
			'',
			'',
		]
		// After the last " - ".
		'Sunrise (Tritonia 358) - Deniz Koyu Remix':                                          [
			'Sunrise (Tritonia 358)',
			'Deniz Koyu Remix',
			'',
			'',
		]
		'Imagine Album Release Special - Intro':                                              [
			'Imagine Album Release Special - Intro',
			'',
			'',
			'',
		]
		// What only looks like one is a title.
		'Armory Dub':                                                                         [
			'Armory Dub',
			'',
			'',
			'',
		]
		'Antara (The Circle) (Dub Mix)':                                                      [
			'Antara (The Circle)',
			'Dub Mix',
			'',
			'',
		]
	} {
		name := track_name('A', title)
		assert [name.title, name.version, name.label, name.notes] == want, title
		// It's the same when it's written back.
		line := TrackLine{
			artist:  'A'
			title:   name.title
			version: name.version
			label:   name.label
			comment: name.notes
		}
		again := track_name('A', format_track_title(line))
		assert [again.title, again.version, again.label, again.notes] == want, title
	}

	// ID is an artist that isn't known.
	for artist in ['ID', 'id', ' Id ', ''] {
		assert track_name(artist, 'ID (ID Remix)') == TrackName{
			version: 'ID Remix'
		}
		assert track_name(artist, ' id ') == TrackName{}
	}
	assert track_name('IDA', 'Idaho (Ideal Mix)') == TrackName{
		artist:  'IDA'
		title:   'Idaho'
		version: 'Ideal Mix'
	}
	// A title that isn't known can have a version that is.
	assert track_name('A', 'ID (Dub Mix)') == TrackName{
		artist:  'A'
		version: 'Dub Mix'
	}
}

fn test_unknown_version() {
	assert unknown_version('ID Remix')? == ' Remix'
	assert unknown_version('id')? == ''
	assert unknown_version('Id & Someone Mashup')? == ' & Someone Mashup'
	assert unknown_version('') == none
	assert unknown_version('Ideal Mix') == none
	assert unknown_version('Dub Mix') == none

	assert version_html('ID Remix') == '<i>ID</i> Remix'
	assert version_html('A & B Remix') == 'A &amp; B Remix'
	assert version_html('') == ''
}

fn test_visible_length() {
	assert visible_length('ID') == 2
	assert visible_length('\x1b[3mID\x1b[23m') == 2
	assert visible_length('pølaroit') == 8
}

fn test_covers() {
	assert cover_id([u8(1), 2, 3]) == '4039058c6f2c0cb4'
	assert cover_id([u8(1), 2, 3]) != cover_id([u8(1), 2, 4])
	assert is_cover_id('4039058c6f2c0cb4')
	assert !is_cover_id('039058c6f2c0cb49')
	assert !is_cover_id('039058c6f2c0cb4')
	assert !is_cover_id('../../../etc/pass')
	assert !is_cover_id('039058c6f2c0cb4g')

	assert cover_html('4039058c6f2c0cb4') == '<img src="/covers/4039058c6f2c0cb4" alt="" width="40" height="40" loading="lazy">'
	assert cover_html('') == ''
	assert cover_html('"><script>') == ''
}

fn test_tracklist_title() {
	assert clean_tracklist_title('Above & Beyond - Group Therapy 600 | 1001Tracklists')! == 'Above & Beyond - Group Therapy 600'
	assert clean_tracklist_title('\n A -  B \n')! == 'A - B'
	// The pages of the site that are not a tracklist.
	for title in ['', ' ', "1001Tracklists ⋅ The World's Leading DJ Tracklist/Playlist Database",
		'1001Tracklists - Search'] {
		if _ := clean_tracklist_title(title) {
			assert false, title
		}
	}

	// The same as the TitleParser of MixNerd.
	assert parse_tracklist_title('Silvio Carrano - Total Freedom 419 2025-11-04') == TitleParts{'Silvio Carrano', 'Total Freedom 419', '2025-11-04', ''}
	assert parse_tracklist_title('Menno De Jong @ A State Of Trance Festival 300, Pettelaarse Schans, Den Bosch, Netherlands 2007-05-17') == TitleParts{'Menno De Jong', 'A State Of Trance Festival 300', '2007-05-17', 'Pettelaarse Schans, Den Bosch, Netherlands'}
	assert parse_tracklist_title('A - B - C 2020-01-02 @ X 2021-03-04') == TitleParts{'A - B', 'C 2020-01-02', '2021-03-04', 'X'}
	// Or "<artist> - <name> @ <location>".
	assert parse_tracklist_title('Andrew Rayel - A State Of Trance Festival @ Palacio De Los Deportes, Mexico City, Mexico 2015-10-10') == TitleParts{'Andrew Rayel', 'A State Of Trance Festival', '2015-10-10', 'Palacio De Los Deportes, Mexico City, Mexico'}
	assert parse_tracklist_title('Armin van Buuren, Maddix - A State Of Trance Festival, Face-2-Face @ Area One, Ahoy, Rotterdam, Netherlands 2025-02-21') == TitleParts{'Armin van Buuren, Maddix', 'A State Of Trance Festival, Face-2-Face', '2025-02-21', 'Area One, Ahoy, Rotterdam, Netherlands'}
	assert parse_tracklist_title('Above & Beyond - Group Therapy Radio, New Year Day @ The SSE Arena, Wembley, United Kingdom 2016-01-01') == TitleParts{'Above & Beyond', 'Group Therapy Radio, New Year Day', '2016-01-01', 'The SSE Arena, Wembley, United Kingdom'}
	assert parse_tracklist_title('Durante, HANA - The Anjunadeep Edition @ Anjunadeep Explorations, Dhërmi, Albania 2022-06-30') == TitleParts{'Durante, HANA', 'The Anjunadeep Edition', '2022-06-30', 'Anjunadeep Explorations, Dhërmi, Albania'}
	assert parse_tracklist_title('Lane 8, Jeremy Olander, Audien + More - Group Therapy Radio, Guest Mix Special 2019-01-01') == TitleParts{'Lane 8, Jeremy Olander, Audien + More', 'Group Therapy Radio, Guest Mix Special', '2019-01-01', ''}
	assert parse_tracklist_title('Above & Beyond - Group Therapy Radio, Journey To ABGT 500 (Part 1) 2022-09-30') == TitleParts{'Above & Beyond', 'Group Therapy Radio, Journey To ABGT 500 (Part 1)', '2022-09-30', ''}
	// A comma is only a location after an @.
	assert parse_tracklist_title('Above & Beyond @ ABGT 200, Ziggo Dome Amsterdam, Netherlands 2016-09-24') == TitleParts{'Above & Beyond', 'ABGT 200', '2016-09-24', 'Ziggo Dome Amsterdam, Netherlands'}
	// The location can be in brackets at the end, without its date.
	assert parse_tracklist_title('Armin van Buuren @ A State Of Trance 320 (Tang Club, Beijing, China 2007-09-30) 2007-10-04') == TitleParts{'Armin van Buuren', 'A State Of Trance 320', '2007-10-04', 'Tang Club, Beijing, China'}
	assert parse_tracklist_title('A @ Show 1 (Live), Club X 2007-10-04') == TitleParts{'A', 'Show 1 (Live)', '2007-10-04', 'Club X'}
	assert parse_tracklist_title('A @ Show (1, 2) 2007-10-04') == TitleParts{'A', 'Show', '2007-10-04', '1, 2'}
	assert parse_tracklist_title('A @ Show (Part 1) 2007-10-04') == TitleParts{'A', 'Show (Part 1)', '2007-10-04', ''}
	assert parse_tracklist_title('A @ Show [B, C] 1 2007-10-04') == TitleParts{'A', 'Show [B, C] 1', '2007-10-04', ''}
	assert parse_tracklist_title('Artist - Show 12, Part 2 2016-09-24') == TitleParts{'Artist', 'Show 12, Part 2', '2016-09-24', ''}
	assert parse_tracklist_title('No date - here') == TitleParts{}
	// The title never has the date.
	assert parse_tracklist_title('No separator 2020-01-02') == TitleParts{'', 'No separator', '2020-01-02', ''}
	assert parse_tracklist_title('Not at the end 2020-01-02 x') == TitleParts{}
	assert tracklist_values(TracklistPage{ title: 'Show 12 2020-01-02' })!['import_name'] == 'Show 12'

	// The episode is the number at the end of the title.
	for title, episode in {
		'Colorcast 291':                              '291'
		'Retro Electro 065':                          '065'
		'Jovani@club 173':                            '173'
		'A State Of Trance Episode 1000':             '1000'
		'ASOT #1000':                                 '1000'
		'Group Therapy Ep.697':                       '697'
		'Show EP12':                                  '12'
		'Ibiza 2026':                                 ''
		'Ibiza Episode 2026':                         '2026'
		'Live Sunset Sessions 7-12-2026':             ''
		'Live, Venue, Netherlands':                   ''
		// What is before a subtitle is first.
		'Colorcast 259, Colorize':                    '259'
		'Symphony 12, 1 Year Episode':                '12'
		'A State Of Trance Festival 450, Day 1':      '450'
		'Group Therapy Radio, Journey To ABGT 500':   '500'
		'Group Therapy Radio, Best Of 2024 (Part 1)': ''
		'':                                           ''
	} {
		assert parse_episode(title) == episode, title
	}
	assert parse_tracklist_title('A - B 2020-1-02') == TitleParts{}
}

fn test_tracklist_values() {
	values := tracklist_values(TracklistPage{
		url:        'https://www.1001tracklists.com/tracklist/1u7zqrvk/x.html'
		title:      'Sound Quelle - Colorcast 291 2026-10-15 | 1001Tracklists'
		duration:   '1:59:47'
		short_link: '1001.tl/1u7zqrvk'
		genre:      ' Trance, Progressive '
		source:     'Colorcast'
		tracks:     [TracklistItem{'A', 'B', '0:00', 'L'}, TracklistItem{'C', 'D', '', ''}]
	})!
	assert values['import_title'] == 'Sound Quelle - Colorcast 291 2026-10-15'
	assert values['import_artist'] == 'Sound Quelle'
	assert values['import_name'] == 'Colorcast 291'
	assert values['import_episode'] == '291'
	assert values['import_date'] == '2026-10-15'
	assert values['import_year'] == '2026'
	assert values['import_genre'] == 'Trance, Progressive'
	assert values['import_grouping'] == 'Colorcast'
	assert values['import_short_link'] == 'https://1001.tl/1u7zqrvk'
	assert values['import_track_count'] == '2'
	assert values['import_tracklist'] == '[00:00:00] 1. A - B [L]\n2. C - D'
	// Every variable has a value.
	for variable in tracklist_variables {
		assert variable.name in values
	}
	// Without a date in the title, the title is all of it.
	plain := tracklist_values(TracklistPage{
		title: 'Something'
	})!
	assert plain['import_name'] == 'Something' && plain['import_artist'] == '' && plain['import_year'] == ''
	// A set at an event has where it was played.
	live := tracklist_values(TracklistPage{
		title: 'Above & Beyond @ ABGT 200, Ziggo Dome Amsterdam, Netherlands 2016-09-24 | 1001Tracklists'
	})!
	assert live['import_name'] == 'ABGT 200' && live['import_episode'] == '200'
	assert live['import_location'] == 'Ziggo Dome Amsterdam, Netherlands'
	assert values['import_location'] == ''

	// The tracklist of a mix is the first address of one on the site.
	assert mix_tracklist_url({
		'urls': 'https://example.com/x\nhttps://www.1001tracklists.com/dj/x/index.html\nhttps://www.1001tracklists.com/tracklist/u5z7151/x.html'
	})? == 'https://www.1001tracklists.com/tracklist/u5z7151/x.html'
	assert mix_tracklist_url({
		'urls': 'https://example.com/tracklist/x'
	}) == none
	assert mix_tracklist_url(map[string]string{}) == none
	assert mix_tracklist_url({
		'urls': 'https://example.com/x\nhttps://1001.tl/1u7zqrvk'
	})? == 'https://1001.tl/1u7zqrvk'
	assert is_tracklist_url('http://1001.TL/1u7zqrvk')
	assert !is_tracklist_url('https://1001.tl/')
	assert !is_tracklist_url('https://x1001.tl/1u7zqrvk')
	if _ := tracklist_values(TracklistPage{ title: '1001Tracklists' }) {
		assert false
	}

	// The defaults are the settings of MixNerd.
	sets := tracklist_sets(tracklist_fields(default_settings()), values)!
	assert sets.map('${it.field}=${it.value}') == ['grouping=Colorcast', 'artist=Sound Quelle',
		'album_artist=Sound Quelle', 'title=Colorcast 291', 'album=2026-10-15 Colorcast 291',
		'date=2026', 'genre=Trance, Progressive', 'comment=https://1001.tl/1u7zqrvk',
		'name=Colorcast 291', 'episode=291', 'tracklist=[00:00:00] 1. A - B [L]\n2. C - D']
	// What the tracklist doesn't have isn't set, unless there is more to it,
	// and what isn't enabled isn't set.
	assert tracklist_sets([TracklistField{'genre', '\${import_genre}', true},
		TracklistField{'comment', 'Genre: \${import_genre}', true},
		TracklistField{'label', 'Fixed', true}, TracklistField{'album', 'Off', false}],
		plain)!.map('${it.field}=${it.value}') == ['comment=Genre:', 'label=Fixed']
	assert substitute('\${import_name} is \${import_name} \${nope}', values) == 'Colorcast 291 is Colorcast 291 \${nope}'
	assert template_names('a \${b} \${c}} \${') == ['b', 'c']
	check_template('\${import_date} \${import_name}')!
	if _ := check_template('\${title}') {
		assert false
	}
	if _ := check_template('\${nope}') {
		assert false
	}

	// An expression is SQL, which has the variables as columns.
	at := {
		'import_name':     'A State Of Trance Festival'
		'import_location': 'Ahoy, Rotterdam'
	}
	optional := "\${{ CASE WHEN import_location = '' THEN import_name ELSE import_name || ' @ ' || import_location END }}"
	assert render_template(optional, at)! == 'A State Of Trance Festival @ Ahoy, Rotterdam'
	assert render_template(optional, values)! == 'Colorcast 291'
	shorter := "\${import_name}\${{ COALESCE(' @ ' || NULLIF(import_location, ''), '') }}"
	assert render_template(shorter, at)! == 'A State Of Trance Festival @ Ahoy, Rotterdam'
	assert render_template(shorter, values)! == 'Colorcast 291'
	// The values are never SQL, and NULL is nothing.
	quoted := {
		'import_name': "It's'); DROP TABLE x; --"
	}
	assert render_template('\${{ UPPER(import_name) }}!', quoted)! == "IT'S'); DROP TABLE X; --!"
	assert render_template("[\${{ NULLIF(import_name, '') }}]", map[string]string{})! == '[]'
	assert template_parts('a \${{ x }} \${b}') == [TemplatePart{
		text: 'a '
	}, TemplatePart{
		expression: 'x'
	}, TemplatePart{
		text: ' '
	}, TemplatePart{
		variable: 'b'
	}]
	assert template_names('\${{ import_name }} \${import_date}') == ['import_date']
	check_template(optional)!
	for bad in ['\${{ nope }}', '\${{ import_name + }}'] {
		if _ := check_template(bad) {
			assert false, bad
		}
	}
	// Only an expression is not set when it is nothing.
	assert tracklist_sets([TracklistField{'location', "\${{ NULLIF(import_location, '') }}", true}],
		values)! == []
	if _ := tracklist_sets([TracklistField{'title', '\${{ CAST(import_name AS INTEGER) }}', true}],
		values) {
		assert false
	}
}

fn test_sync_date() {
	path := '/mixes/2020-01-01/cc291.mp3'
	// A day of the file is first.
	assert sync_date('2026-10-15', 'Colorcast 291 2025-01-02', path) == '2026-10-15'
	// Then a day in the title, the one furthest right.
	assert sync_date('2026', 'Colorcast 291 2026-10-15', path) == '2026-10-15'
	assert sync_date('2026-10', '2010.05.07 Symphony #10', path) == '2010-05-07'
	assert sync_date('', 'Live (2019/07/20) at Tomorrowland', path) == '2019-07-20'
	assert sync_date('', '2019-07-20 re-run of 2018-07-21', path) == '2018-07-21'
	// Then a day in where it is, the one furthest right.
	assert sync_date('2026', 'Colorcast 291', path) == '2020-01-01'
	assert sync_date('', 'Colorcast 291', '/2020-01-01/cc 2021-02-03.mp3') == '2021-02-03'
	// Then the date of the file, as it is.
	assert sync_date('2026', 'Colorcast 291', '/mixes/cc291.mp3') == '2026'
	assert sync_date('', 'Colorcast 291', '/mixes/cc291.mp3') == ''
	// Not part of a longer number, and a real day.
	assert sync_date('2026', 'ID 12026-10-15', '/a.mp3') == '2026'
	assert sync_date('2026', 'Mix 2026-13-45', '/a.mp3') == '2026'
}

fn test_title_without_date() {
	assert title_without_date('Colorcast 291 2026-10-15') == 'Colorcast 291'
	assert title_without_date('2010-05-07 Symphony #10') == 'Symphony #10'
	assert title_without_date('Group Therapy 500 - 2022.09.30') == 'Group Therapy 500'
	assert title_without_date('(2022/09/30) Live: Main Stage') == 'Live: Main Stage'
	assert title_without_date('Episode 1000 [2021-01-14]') == 'Episode 1000'
	assert title_without_date('  Guest Mix  ') == 'Guest Mix'
	// A date in the middle goes too, and what was after it stays apart.
	assert title_without_date('Live 2016-09-24 Amsterdam') == 'Live Amsterdam'
	assert title_without_date('Live - 2016-09-24 - Amsterdam') == 'Live - Amsterdam'
	assert title_without_date('Colorcast 291 (2026.10.15) Guest') == 'Colorcast 291 Guest'
	// It's the one furthest right, which is the date that a sync takes.
	assert title_without_date('2019-07-20 re-run 2018-07-21') == '2019-07-20 re-run'
	// What isn't a date stays, and so does a title that is only a date.
	assert title_without_date('Mix 12016-09-24') == 'Mix 12016-09-24'
	assert title_without_date('2016-09-24') == '2016-09-24'
	assert title_without_date('') == ''
}

fn test_is_tracklists_url() {
	assert is_tracklists_url('https://www.1001tracklists.com/tracklist/2htg687k/x.html')
	assert is_tracklists_url('https://1001tracklists.com/')
	assert !is_tracklists_url('https://not1001tracklists.com/')
	assert !is_tracklists_url('https://1001tracklists.com.example.org/')
	assert !is_tracklists_url('http://127.0.0.1:8080/views/abc')
	assert !is_tracklists_url('')
}

fn test_bookmarklet() {
	with := Tabs{
		address: '127.0.0.1:8080'
	}.shell('x', '', '', '')
	// The bookmark is only on the edit page of a mix, not on every page.
	assert !with.contains('Send to turnip')
	tabs := Tabs{
		address: '127.0.0.1:8080'
	}
	section := tracklists_section(tabs, {
		'id':     '1aaaaaaa'
		'artist': 'Sound Quelle'
		'title':  'Colorcast 291'
	}, '/views/5abcdef0')
	assert section.contains('f.action=&#34;http://127.0.0.1:8080/import&#34;')
	assert tabs.bookmarklet().contains('JSON.stringify(tracklistData())') && !tabs.bookmarklet().contains('\n')
	assert section.contains('>Send to turnip</a>')
	assert section.contains('<a href="/mixes/1aaaaaaa/find?from=%2Fviews%2F5abcdef0">Search 1001Tracklists for <b>Sound Quelle Colorcast 291</b></a>')
	assert section.contains('<ol>') && section.contains('<li>')
	assert is_host('localhost:8080') && is_host('[::1]:8080') && is_host('turnip.local')
	assert !is_host('') && !is_host('a"b') && !is_host('a/b')
}

fn test_id3_text_frame() {
	// ID3v2.3 is ISO-8859-1 when it can be, and otherwise UTF-16.
	assert id3_text_frame(3, 'TIT2', 'Café') == [u8(`T`), `I`, `T`, `2`, 0, 0, 0, 5, 0, 0, 0,
		`C`, `a`, `f`, 0xe9]
	assert id3_text_frame(3, 'TIT2', 'A–')[4..] == [u8(0), 0, 0, 7, 0, 0, 1, 0xff, 0xfe, `A`,
		0, 0x13, 0x20]
	// ID3v2.4 is UTF-8, and its size has 7 bits in each byte.
	assert id3_text_frame(4, 'TIT2', 'é')[4..] == [u8(0), 0, 0, 3, 0, 0, 3, 0xc3, 0xa9]
	assert id3_text_frame(4, 'TIT2', 'x'.repeat(200))[4..8] == [u8(0), 0, 1, 73]
	for version in [3, 4] {
		for value in ['', 'Group Therapy 698 !', 'été – ♥ 𝄞'] {
			assert id3_decode_text(id3_text_frame(version, 'TIT2', value)[10..]) == value
		}
	}
}

fn test_id3_frames() {
	artist := id3_text_frame(3, 'TPE1', 'Artist')
	old := id3_text_frame(3, 'TIT2', 'Old')
	grouping := id3_text_frame(3, 'GRP1', 'Colorcast')
	mut tag := []u8{}
	tag << artist
	tag << old
	tag << grouping
	tag << old
	tag << []u8{len: 20}
	frames := id3_parse_frames(tag, 3)!
	assert frames.map(it.id) == ['TPE1', 'TIT2', 'GRP1', 'TIT2']
	assert id3_join(frames) == tag[..tag.len - 20]
	assert id3_parse_frames([]u8{len: 30}, 3)!.len == 0

	// A frame is where the first one was, the other frames and their order are
	// kept, and there is only one of it.
	title := id3_put_text(frames, 3, 'TIT2', 'A new title')
	assert title.map(it.id) == ['TPE1', 'TIT2', 'GRP1']
	assert title[1].raw == id3_text_frame(3, 'TIT2', 'A new title')
	assert title[0].raw == artist && title[2].raw == grouping
	// It's after the other frames when there wasn't one, and it's removed
	// without a value.
	assert id3_put_text(frames, 3, 'TALB', 'Album').map(it.id) == ['TPE1', 'TIT2', 'GRP1', 'TIT2',
		'TALB']
	assert id3_put_text(frames, 3, 'TIT2', '').map(it.id) == ['TPE1', 'GRP1']
	assert id3_put_text(frames, 3, 'TALB', '').map(it.id) == ['TPE1', 'TIT2', 'GRP1', 'TIT2']

	// A tag that can't be read is not changed.
	mut broken := artist.clone()
	broken << [u8(`T`), `I`, `T`, `2`, 0, 0, 9, 9, 0, 0, 1]
	mut after := artist.clone()
	after << [u8(0), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7]
	for bad in [broken, after] {
		if _ := id3_parse_frames(bad, 3) {
			assert false
		}
	}
}

fn test_id3_set_field() {
	for version in [3, 4] {
		none_yet := []Id3Frame{}
		// The fields that are a text frame.
		for field, id in id3_text_fields {
			set := id3_set_field(none_yet, version, field, 'Value – ${field}')!
			assert set.map(it.id) == [id]
			assert id3_decode_text(set[0].raw[10..]) == 'Value – ${field}'
			assert id3_set_field(set, version, field, '')!.len == 0
		}
		// Every field can be written.
		// (A cover is the file of an image, see test_set_cover.)
		for field in id3_fields.filter(it != 'cover') {
			assert id3_set_field(none_yet, version, field, '2026')!.len > 0, field
		}
		if _ := id3_set_field(none_yet, version, 'loved', 'true') {
			assert false
		}

		// The grouping is where the file has it, and GRP1 otherwise.
		grp1 := Id3Frame{'GRP1', id3_text_frame(version, 'GRP1', 'Old')}
		tit1 := Id3Frame{'TIT1', id3_text_frame(version, 'TIT1', 'Old')}
		assert id3_set_field(none_yet, version, 'grouping', 'New')!.map(it.id) == ['GRP1']
		assert id3_set_field([tit1], version, 'grouping', 'New')!.map(it.id) == ['TIT1']
		both := id3_set_field([tit1, grp1], version, 'grouping', 'New')!
		assert both.map(it.id) == ['TIT1', 'GRP1']
		assert id3_decode_text(both[1].raw[10..]) == 'New'
		assert id3_set_field([tit1, grp1], version, 'grouping', '')!.len == 0

		// The comment is the one without a description.
		other := Id3Frame{'COMM', id3_frame(version, 'COMM', [u8(0), `e`, `n`, `g`, `i`, `T`, `u`,
			`n`, 0, `x`])}
		plain := Id3Frame{'COMM', id3_comment_frame(version, 'Old')}
		assert !id3_is_plain_comment(other)
		assert id3_is_plain_comment(plain)
		assert id3_is_plain_comment(Id3Frame{'COMM', id3_comment_frame(version, 'Old – ♥')})
		comment := id3_set_field([other, plain], version, 'comment', 'New – ♥')!
		assert comment.len == 2
		assert comment[0].raw == other.raw
		assert comment[1].raw == id3_comment_frame(version, 'New – ♥')
		assert id3_set_field([other, plain], version, 'comment', '')!.map(it.raw) == [
			other.raw,
		]
		assert id3_set_field([other], version, 'comment', 'New')!.len == 2
	}

	// A comment is the encoding, the language, an empty description and the
	// text.
	assert id3_comment_frame(3, 'Hi')[10..] == [u8(0), `e`, `n`, `g`, 0, `H`, `i`]
	assert id3_comment_frame(4, 'é')[10..] == [u8(3), `e`, `n`, `g`, 0, 0xc3, 0xa9]
	assert id3_comment_frame(3, '–')[10..] == [u8(1), `e`, `n`, `g`, 0xff, 0xfe, 0, 0, 0xff,
		0xfe, 0x13, 0x20]

	// ID3v2.4 has the date in one frame.
	old_year := Id3Frame{'TYER', id3_text_frame(4, 'TYER', '2001')}
	v4 := id3_set_field([old_year], 4, 'date', '2010-05-07')!
	assert v4.map(it.id) == ['TDRC']
	assert id3_decode_text(v4[0].raw[10..]) == '2010-05-07'
	assert id3_decode_text(id3_set_field([]Id3Frame{}, 4, 'date', '2010-05')![0].raw[10..]) == '2010-05'
	assert id3_set_field(v4, 4, 'date', '')!.len == 0

	// ID3v2.3 has the year, and the day and the month, in two.
	old_date := Id3Frame{'TDRC', id3_text_frame(3, 'TDRC', '2001')}
	// A time of day would be read as part of the date.
	old_time := Id3Frame{'TIME', id3_text_frame(3, 'TIME', '0000')}
	v3 := id3_set_field([old_date, old_time], 3, 'date', '2010-05-07')!
	assert v3.map(it.id) == ['TYER', 'TDAT']
	assert v3.map(id3_decode_text(it.raw[10..])) == ['2010', '0705']
	year := id3_set_field(v3, 3, 'date', '2026')!
	assert year.map(it.id) == ['TYER']
	assert id3_decode_text(year[0].raw[10..]) == '2026'
	assert id3_set_field(v3, 3, 'date', '')!.len == 0
	for version, date in {
		3: '2010-05'
		4: 'May 2010'
	} {
		if _ := id3_set_field([]Id3Frame{}, version, 'date', date) {
			assert false, date
		}
	}
}

fn test_id3_write_fields() {
	audio := 'not really audio'.repeat(1000).bytes()
	for version in [u8(3), 4] {
		path := os.join_path(os.temp_dir(), 'turnip_id3_test_${os.getpid()}_${version}.mp3')
		defer {
			os.rm(path) or {}
		}
		mut frames := id3_text_frame(version, 'TPE1', 'Sound Quelle')
		frames << id3_text_frame(version, 'TIT2', 'Colorcast 291')
		frames << id3_text_frame(version, 'GRP1', 'Colorcast')
		// A tag of 100 bytes, so there is some padding.
		mut content := [u8(`I`), `D`, `3`, version, 0, 0, 0, 0, 0, 100]
		content << frames
		content << []u8{len: 100 - frames.len}
		content << audio
		os.write_file_array(path, content)!

		// It fits in the padding, so the file is the same size.
		id3_write_fields(path, [SetArg{'title', 'Colorcast 291 – ♥'}])!
		assert id3_text_frames(path) == {
			'TPE1': 'Sound Quelle'
			'TIT2': 'Colorcast 291 – ♥'
			'GRP1': 'Colorcast'
		}
		assert os.file_size(path) == u64(content.len)
		assert os.read_bytes(path)![110..] == audio

		// It doesn't fit, so the tag is larger and the audio is after it.
		long := 'A long title. '.repeat(20)
		id3_write_fields(path, [SetArg{'title', long}])!
		assert id3_text_frames(path)['TIT2'] == long.trim_space()
		assert id3_text_frames(path)['GRP1'] == 'Colorcast'
		after := os.read_bytes(path)!
		assert after.len > content.len + id3_padding
		assert after[after.len - audio.len..] == audio
		assert after[10 + id3_syncsafe(after[6..10])..] == audio
		assert os.ls(os.temp_dir())!.filter(it.contains('turnip_id3_test_${os.getpid()}_${version}.mp3.turnip-')).len == 0

		// Several fields in one write, where one is added and one is removed.
		id3_write_fields(path, [SetArg{'album', 'An album'}, SetArg{'artist', ''},
			SetArg{'grouping', 'Other'}, SetArg{'genre', 'Trance'}])!
		assert id3_text_frames(path) == {
			'TIT2': long.trim_space()
			'GRP1': 'Other'
			'TALB': 'An album'
			'TCON': 'Trance'
		}

		// Nothing is written when one of the fields can't be.
		before := os.read_bytes(path)!
		if _ := id3_write_fields(path, [SetArg{'title', 'x'}, SetArg{'date', 'someday'}]) {
			assert false
		}
		assert os.read_bytes(path)! == before
	}

	// The files that have no tag that can be written are not changed.
	for content in ['no tag at all', 'ID3\x02\x00\x00\x00\x00\x00\x00', 'ID3\x04\x00\x80\x00\x00\x00\x00'] {
		path := os.join_path(os.temp_dir(), 'turnip_id3_test_${os.getpid()}_bad.mp3')
		os.write_file(path, content)!
		if _ := id3_write_fields(path, [SetArg{'title', 'x'}]) {
			assert false, content
		}
		assert os.read_file(path)! == content
		os.rm(path)!
	}
}

fn test_split_number_total() {
	for tag, expected in {
		'5':       ['5', '']
		'5/12':    ['5', '12']
		' 5 / 12': ['5', '12']
		'/12':     ['', '12']
		'':        ['', '']
	} {
		number, total := split_number_total(tag)
		assert [number, total] == expected, tag
	}
}

fn test_id3_number_and_total() {
	text := fn (frames []Id3Frame) []string {
		return frames.map('${it.id}=${id3_decode_text(it.raw[10..])}')
	}
	for version in [3, 4] {
		mut frames := []Id3Frame{}
		// The number and the total are one frame, and setting one keeps the
		// other.
		frames = id3_set_field(frames, version, 'track_number', '5')!
		assert text(frames) == ['TRCK=5']
		frames = id3_set_field(frames, version, 'track_total', '12')!
		assert text(frames) == ['TRCK=5/12']
		frames = id3_set_field(frames, version, 'track_number', '6')!
		assert text(frames) == ['TRCK=6/12']
		frames = id3_set_field(frames, version, 'disc_number', '1/2')!
		assert text(frames) == ['TRCK=6/12', 'TPOS=1/2']
		frames = id3_set_field(frames, version, 'disc_total', '3')!
		assert text(frames) == ['TRCK=6/12', 'TPOS=1/3']
		frames = id3_set_field(frames, version, 'track_total', '')!
		assert text(frames) == ['TRCK=6', 'TPOS=1/3']
		// Without either of them there is no frame.
		frames = id3_set_field(id3_set_field(frames, version, 'disc_number', '')!, version, 'disc_total',
			'')!
		assert text(frames) == ['TRCK=6']
		if _ := id3_set_field(frames, version, 'track_total', '1/2') {
			assert false
		}
	}
}

fn test_id3_total_needs_a_number() {
	path := os.join_path(os.temp_dir(), 'turnip_id3_test_${os.getpid()}_total.mp3')
	defer {
		os.rm(path) or {}
	}
	mut content := [u8(`I`), `D`, `3`, 3, 0, 0, 0, 0, 0, 100]
	content << []u8{len: 100}
	content << 'audio'.bytes()
	os.write_file_array(path, content)!

	// A total on its own is refused, and the file is not changed.
	if _ := id3_write_fields(path, [SetArg{'track_total', '12'}]) {
		assert false
	}
	assert os.read_bytes(path)! == content
	id3_write_fields(path, [SetArg{'track_number', '5'}, SetArg{'track_total', '12'},
		SetArg{'disc_number', '1/2'}])!
	assert id3_text_frames(path) == {
		'TRCK': '5/12'
		'TPOS': '1/2'
	}
	if _ := id3_write_fields(path, [SetArg{'disc_number', ''}]) {
		assert false
	}
	// They can be removed together, in either order.
	id3_write_fields(path, [SetArg{'disc_number', ''}, SetArg{'disc_total', ''}])!
	id3_write_fields(path, [SetArg{'track_total', ''}, SetArg{'track_number', ''}])!
	assert id3_text_frames(path).len == 0
}

fn test_jpeg_dimensions() {
	// The start of the image, a segment to skip, and then the start of frame
	// with a height of 180 and a width of 256.
	mut jpeg := [u8(0xff), 0xd8, 0xff, 0xe0, 0, 4, 1, 2, 0xff, 0xdb, 0, 3, 9]
	for marker in [u8(0xc0), 0xc2] {
		mut image := jpeg.clone()
		image << [u8(0xff), 0xff, marker, 0, 11, 8, 0, 180, 1, 0, 3]
		width, height := jpeg_dimensions(image) or { panic('no dimensions') }
		assert width == 256 && height == 180
	}
	// A table is not a frame, and what isn't a JPEG has none.
	jpeg << [u8(0xff), 0xc4, 0, 9, 8, 0, 180, 1, 0, 3, 0]
	for data in [jpeg, 'not an image'.bytes(), []u8{}, [u8(0xff), 0xd8, 0xff, 0xc0, 0, 11]] {
		if _, _ := jpeg_dimensions(data) {
			assert false
		}
	}
}

fn test_add_cover() {
	path := os.join_path(os.temp_dir(), 'turnip_cover_test_${os.getpid()}.turnip')
	os.rm(path) or {}
	defer {
		for file in os.glob('${path}*') or { [] } {
			os.rm(file) or {}
		}
	}
	init_db(path)!
	mut db := open_db(path)!
	defer {
		db.close()
	}
	data := [u8(0xff), 0xd8, 0xff, 0xc0, 0, 11, 8, 0, 200, 0, 100, 3]
	mut ids := map[string]bool{}
	cover := Cover{
		id:   cover_id(data)
		data: data
	}
	add_cover(mut db, mut ids, cover)!
	add_cover(mut db, mut ids, cover)!
	mut rows := 0
	for row in db.query('SELECT content_type, format, size, width, height FROM covers')! {
		rows++
		assert row.get_string('CONTENT_TYPE')! == 'image/jpeg'
		assert row.get_string('FORMAT')! == 'jpeg'
		assert row.get_int('SIZE')! == 12
		assert row.get_int('WIDTH')! == 100
		assert row.get_int('HEIGHT')! == 200
	}
	assert rows == 1
}

fn test_quote_names() {
	// GROUPING is a word of SQL, so it's a name only in quotes.
	assert quote_names('SELECT grouping, mix_grouping FROM mixes_data') == 'SELECT "GROUPING", mix_grouping FROM mixes_data'
	assert quote_names("WHERE Grouping = 'grouping' ORDER BY GROUPING") == 'WHERE "GROUPING" = \'grouping\' ORDER BY "GROUPING"'
	assert quote_names('SELECT "GROUPING", "grouping" FROM groupings') == 'SELECT "GROUPING", "grouping" FROM groupings'
	assert quote_names("WHERE title = 'it''s a grouping' AND grouping IS NULL") == 'WHERE title = \'it\'\'s a grouping\' AND "GROUPING" IS NULL'
	assert quote_names('grouping') == '"GROUPING"'
	assert quote_names("WHERE x = 'grouping") == "WHERE x = 'grouping"
	assert quoted_name('grouping') == '"GROUPING"'
	assert quoted_name('genre') == 'genre'
}

fn test_views_command() {
	path := library_db('views_command')!
	defer {
		remove_db(path)
	}

	// A view is added with the usual name and query, or with what is set. A
	// query can be only what follows the FROM.
	usual := create_view(path, 'tracks', [])!
	assert usual.name == 'Tracks 2'
	assert usual.query == ''
	assert !usual.is_main
	added := create_view(path, 'mixes', [SetArg{'name', 'Loved'}, SetArg{'query', 'WHERE mix_loved'},
		SetArg{'main', 'true'}])!
	assert added.name == 'Loved'
	// The query is kept as it's given, and only run with the rest of it.
	assert added.query == 'WHERE mix_loved'
	assert added.is_main
	assert find_views(path)!.filter(it.is_main).map(it.id) == [added.id]
	assert find_views(path)!.last().id == added.id

	// What is set of a view is changed, and the last of the same field is the
	// one that is set.
	changed := update_view(path, added.id, [SetArg{'name', 'x'}, SetArg{'name', ' To hear '},
		SetArg{'query', 'SELECT mix_title FROM mixes WHERE NOT mix_listened'}])!
	assert changed.name == 'To hear'
	assert changed.query == 'SELECT mix_title FROM mixes WHERE NOT mix_listened'
	assert changed.is_main
	assert update_view(path, usual.id, [SetArg{'main', 'yes'}])!.is_main
	assert !find_view(path, added.id)!.is_main
	// No query is the usual one.
	assert update_view(path, added.id, [SetArg{'query', ''}])!.query == ''

	// Nothing is changed when any of it is wrong.
	for set in [SetArg{'kind', 'tracks'}, SetArg{'name', ' '}, SetArg{'query', 'WHERE nothing = 1'},
		SetArg{'query', 'DELETE FROM mixes'}, SetArg{'main', 'false'}, SetArg{'main', 'maybe'}] {
		if _ := update_view(path, added.id, [SetArg{'name', 'Other'}, set]) {
			assert false, '${set.field}=${set.value}'
		}
		if _ := create_view(path, 'mixes', [set]) {
			// A view can be added without a name, which is then the usual one.
			assert set.field == 'name', '${set.field}=${set.value}'
		}
	}
	assert find_view(path, added.id)!.name == 'To hear'
	if _ := update_view(path, 'nothing', [SetArg{'name', 'x'}]) {
		assert false
	}
	if _ := create_view(path, 'albums', []) {
		assert false
	}

	// The commands that the app runs.
	assert views_command(default_db_path, ['--add', 'mixes'], []) == ['views', '--add', 'mixes']
	assert views_command('x.turnip', ['abc'], [SetArg{'name', 'A b'}, SetArg{'main', 'true'}]) == [
		'views',
		'--db',
		'x.turnip',
		'abc',
		'-set-name=A b',
		'-set-main=true',
	]
	assert tracks_kind.view_query(' where mix_count > 1 order by title ') == 'SELECT ${tracks_kind.app_fields.join(', ')}\nFROM tracks\nwhere mix_count > 1 order by title'
}

fn test_fields() {
	path := library_db('fields')!
	defer {
		remove_db(path)
	}

	// The fields table has every field of every kind, as the kinds are.
	mut db := open_db(path)!
	all := read_fields(mut db, '')!
	db.close()
	mut total := 0
	for kind in kinds {
		total += kind.fields.len
		assert find_fields(path, kind) == kind.registry()
		assert kind.registry().map(it.column_name) == kind.sorted_fields().map(it.name)
		assert kind.registry().all(it.table_name == kind.name)
		// What can be set is what the command sets.
		assert kind.registry().filter(it.updatable).map(it.short_name()).sorted() == kind.set_fields().sorted()
		assert kind.registry().all(it.updatable == (it.cli_name != ''))
	}
	assert all.len == total
	assert all[0].table_name == kinds[0].name

	by_name := fn (kind Kind, name string) FieldRow {
		return kind.registry().filter(it.short_name() == name)[0]
	}
	assert by_name(mixes_kind, 'album_artist') == FieldRow{
		table_name:   'mixes'
		column_name:  'mix_album_artist'
		cli_name:     '-set-album-artist'
		type_name:    'text'
		updatable:    true
		id3_tag:      'TPE2'
		description:  'The album artist.'
		group_name:   'Audio file'
		order_number: 7
	}
	bit_rate := by_name(mixes_kind, 'bit_rate')
	assert !bit_rate.updatable && bit_rate.cli_name == '' && bit_rate.id3_tag == ''
	assert by_name(mixes_kind, 'grouping').id3_tag == 'GRP1'
	assert by_name(mixes_kind, 'track_total').id3_tag == 'TRCK'
	assert by_name(mixes_kind, 'comment').type_name == 'textbox'
	assert by_name(mixes_kind, 'audio_modified_time').type_name == 'timestamp'
	assert by_name(mixes_kind, 'loved').id3_tag == ''
	assert by_name(mixes_kind, 'listened').cli_name == '-set-listened'
	// Every field of the audio file that can be set has its frame.
	assert mixes_kind.registry().filter(it.id3_tag != '').map(it.short_name()).sorted() == id3_fields.sorted()
	// The title of a track is not the one of an audio file.
	assert by_name(tracks_kind, 'title').id3_tag == ''
	assert by_name(tracks_kind, 'loved').cli_name == '-set-loved'

	// The table is what is listed, and it's written again when it's not what
	// the kinds are. Without a database it's what a new one would have.
	assert first_column(path, "SELECT id3_tag FROM fields WHERE table_name = 'mixes' AND column_name = 'mix_title'")! == [
		'TIT2',
	]
	db = open_db(path)!
	db.query("UPDATE fields SET description = 'Changed' WHERE column_name = 'track_title'")!
	db.close()
	assert find_fields(path, tracks_kind).filter(it.column_name == 'track_title')[0].description == 'Changed'
	db = open_db(path)!
	write_fields(mut db)!
	db.close()
	assert find_fields(path, tracks_kind) == tracks_kind.registry()
	assert find_fields(path + '.nothing', genres_kind) == genres_kind.registry()
}

// test_files are the tiny audio files of testdata, which are a fifth of a
// second of silence each. asot-1.mp3 has a tag of ID3v2.4 (with its grouping in
// TIT1) and asot-2.mp3 has one of ID3v2.3 (with its grouping in GRP1), which are in the same grouping (in another case) and have the same
// artist in different fields. other.mp3 is of another grouping. untagged.mp3
// has no tag, so it can't be written.
const test_files = ['asot-1.mp3', 'asot-2.mp3', 'other.mp3', 'untagged.mp3']

// audio_files copies some of test_files to a new directory for what writes the
// files, and returns it. It's removed with os.rmdir_all.
fn audio_files(name string, files []string) !string {
	dir := os.join_path(os.temp_dir(), 'turnip_${name}_test_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	for file in files {
		assert file in test_files || file == 'guest-1.m4a'
		os.cp(os.join_path(@VMODROOT, 'testdata', file), os.join_path(dir, file))!
	}

	// As the database has the paths.
	return os.real_path(dir)
}

fn test_set_names() {
	dir := audio_files('names', ['asot-1.mp3', 'asot-2.mp3', 'other.mp3'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	one := os.join_path(dir, 'asot-1.mp3')
	two := os.join_path(dir, 'asot-2.mp3')
	three := os.join_path(dir, 'other.mp3')
	init_db(path)!
	sync(path, [dir], false)!
	names := fn [path] (table string) []string {
		key := (kind_of(table) or { panic(table) }).key
		return first_column(path, 'SELECT ${key} FROM ${table} ORDER BY ${key}') or { panic(err) }
	}
	mixes := fn [path] (field string) []string {
		return first_column(path, 'SELECT mix_${field} FROM mixes ORDER BY mix_title') or { panic(err) }
	}
	ids := mixes('id')
	assert names('groupings') == ['ASOT', 'Other']

	// A grouping is renamed in the files of its mixes (whatever the case of
	// theirs), and only that field of them. Its row keeps what only the
	// database has.
	mut db := open_db(path)!
	db.query('INSERT INTO grouping_urls ("GROUPING", url) VALUES (\'ASOT\', \'https://example.com/asot\')')!
	db.close()
	assert set_kind(path, groupings_kind, ['ASOT'], [SetArg{'loved', 'true'},
		SetArg{'notes', 'Weekly'}, SetArg{'name', ' A State of Trance '}])! == [
		'A State of Trance',
	]
	assert names('groupings') == ['A State of Trance', 'Other']
	assert mixes('grouping') == ['A State of Trance', 'A State of Trance', 'Other']
	assert id3_text_frames(one)['TIT1'] == 'A State of Trance'
	assert id3_text_frames(two)['GRP1'] == 'A State of Trance'
	assert id3_text_frames(three)['TIT1'] == 'Other'
	assert id3_text_frames(one)['TIT2'] == 'ASOT 1'
	assert id3_text_frames(one)['TPE1'] == 'Armin'
	assert mixes('id') == ids
	assert run_query(path, "SELECT grouping_loved, grouping_notes, grouping_mix_count, grouping_url_count, grouping_urls FROM groupings WHERE grouping_name = 'A State of Trance'")!.rows[0].map(it.text) == [
		'true',
		'Weekly',
		'2',
		'1',
		'https://example.com/asot',
	]

	// The name of another one makes its mixes the ones of that, and it stays
	// without them.
	assert set_kind(path, groupings_kind, ['Other'], [SetArg{'name', 'a state of trance'}])! == [
		'Other',
	]
	assert names('groupings') == ['A State of Trance', 'Other']
	assert first_column(path, 'SELECT grouping_mix_count FROM groupings ORDER BY grouping_name')! == [
		'3',
		'0',
	]
	assert id3_text_frames(three)['TIT1'] == 'a state of trance'

	// No name removes it from the mixes, which are then the ones without one.
	assert set_kind(path, groupings_kind, ['A State of Trance'], [SetArg{'name', ''}])! == [
		'A State of Trance',
	]
	assert 'TIT1' !in id3_text_frames(one)
	assert first_column(path, "SELECT grouping_mix_count FROM groupings WHERE grouping_name = ''")! == [
		'3',
	]
	// The mixes without one can be given one, and the row for them stays.
	assert set_kind(path, groupings_kind, [''], [SetArg{'name', 'Shows'}])! == ['']
	assert names('groupings') == ['', 'A State of Trance', 'Other', 'Shows']
	assert mixes('grouping') == ['Shows', 'Shows', 'Shows']

	// An artist is the artist and the album artist, each where it is.
	assert names('artists') == ['Armin', 'Someone']
	assert set_kind(path, artists_kind, ['Armin'], [SetArg{'name', 'Armin van Buuren'}])! == [
		'Armin van Buuren',
	]
	assert names('artists') == ['Armin van Buuren', 'Someone']
	assert mixes('artist') == ['Armin van Buuren', 'Someone', 'Someone']
	assert id3_text_frames(one)['TPE1'] == 'Armin van Buuren'
	assert id3_text_frames(one)['TPE2'] == 'Armin van Buuren'
	assert id3_text_frames(two)['TPE1'] == 'Someone'
	assert id3_text_frames(two)['TPE2'] == 'Armin van Buuren'
	assert 'TPE2' !in id3_text_frames(three)
	assert first_column(path, "SELECT artist_mix_count FROM artists WHERE artist_name = 'Armin van Buuren'")! == [
		'2',
	]

	// A genre and a label.
	assert set_kind(path, genres_kind, ['Trance'], [SetArg{'name', 'Uplifting'}])! == [
		'Uplifting',
	]
	assert names('genres') == ['House', 'Uplifting']
	assert id3_text_frames(two)['TCON'] == 'Uplifting'
	assert id3_text_frames(three)['TCON'] == 'House'
	// A label is only of tracks, so a mix doesn't have one, and one that no
	// track has is renamed.
	assert names('labels') == []
	{
		mut label_db := open_db(path)!
		mut labels := table_names(mut label_db, 'labels')!
		add_name(mut label_db, 'labels', mut labels, 'Armada')!
		label_db.close()
	}
	assert set_kind(path, labels_kind, ['Armada'], [SetArg{'name', 'Armada Music'},
		SetArg{'notes', 'A label'}, SetArg{'notes', ''}])! == ['Armada Music']
	assert names('labels') == ['Armada Music']
	assert run_query(path, 'SELECT label_notes, label_track_count FROM labels')!.rows[0].map(it.text) == [
		'',
		'0',
	]

	// What isn't there, and the same name.
	if _ := set_kind(path, genres_kind, ['Nothing'], [SetArg{'name', 'x'}]) {
		assert false
	}
	assert set_kind(path, genres_kind, ['House'], [SetArg{'name', 'House'}])! == ['House']

	// The fields say where a name is from.
	assert artists_kind.registry().filter(it.column_name == 'artist_name')[0].id3_tag == 'TPE1, TPE2'
	assert groupings_kind.registry().filter(it.column_name == 'grouping_name')[0].cli_name == '-set-name'
	assert genres_kind.set_fields() == ['loved', 'name', 'urls']
	assert labels_kind.set_fields() == ['loved', 'name', 'notes', 'urls']
}

fn test_set_stops_at_a_file() {
	dir := audio_files('stops', test_files)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	one := os.join_path(dir, 'asot-1.mp3')
	two := os.join_path(dir, 'asot-2.mp3')
	other := os.join_path(dir, 'other.mp3')
	untagged := os.join_path(dir, 'untagged.mp3')
	init_db(path)!
	assert sync(path, [dir], false)!.added == 4
	id_of := fn [path] (file string) string {
		return first_column(path, 'SELECT mix_id FROM mixes WHERE mix_path = ${sql_text(file)}') or {
			panic(err)
		}[0]
	}
	// The mix of a file as it is in the database.
	mix := fn [path] (file string) []string {
		return run_query(path, 'SELECT mix_title, mix_loved, mix_listened_count, mix_genre FROM mixes WHERE mix_path = ${sql_text(file)}') or {
			panic(err)
		}.rows[0].map(it.text)
	}
	assert mix(one) == ['ASOT 1', 'false', '0', 'Trance']
	assert mix(untagged) == ['', 'false', '0', '']
	before := os.read_bytes(untagged)!
	other_before := os.read_bytes(other)!

	// The second file can't be written, so it stops there: the one before it is
	// changed (the file and the database), and that one and the one after it
	// are not at all, also what only the database has of them.
	sets := [SetArg{'title', 'New'}, SetArg{'loved', 'true'}, SetArg{'listened', 'true'}]
	set_mixes(path, [id_of(one), id_of(untagged), id_of(other)], sets) or {
		assert err.msg().contains(untagged)
		assert err.msg().contains('1 before it was changed and 1 after it was not')
	}
	assert mix(one) == ['New', 'true', '1', 'Trance']
	assert id3_text_frames(one)['TIT2'] == 'New'
	assert mix(untagged) == ['', 'false', '0', '']
	assert os.read_bytes(untagged)! == before
	assert mix(other) == ['Other', 'false', '0', 'House']
	assert os.read_bytes(other)! == other_before
	// What is counted is of what was changed.
	assert first_column(path, "SELECT genre_listened_count FROM genres WHERE genre_name = 'Trance'")! == [
		'1',
	]
	assert first_column(path, 'SELECT COUNT(*) FROM listened')! == ['1']

	// What only the database has is set without the file, so that one can be.
	set_mixes(path, [id_of(untagged)], [SetArg{'loved', 'true'}, SetArg{'listened', 'true'}])!
	assert mix(untagged) == ['', 'true', '1', '']
	assert os.read_bytes(untagged)! == before

	// A file that is gone is the same: nothing of it or after it.
	os.rm(two)!
	set_mixes(path, [id_of(two), id_of(other)], [SetArg{'genre', 'Techno'}, SetArg{'loved', 'true'}]) or { assert err.msg().contains(two) }
	assert mix(two) == ['ASOT 2', 'false', '0', 'Trance']
	assert mix(other) == ['Other', 'false', '0', 'House']
	// A mix that isn't there is found before anything is changed.
	if _ := set_mixes(path, [id_of(other), 'nothing'], [SetArg{'loved', 'true'}]) {
		assert false
	}
	assert mix(other) == ['Other', 'false', '0', 'House']

	// A name stops in the same way: the mixes before the file have the new
	// name, and the row is not renamed as there are still mixes of it.
	os.cp(os.join_path(@VMODROOT, 'testdata', 'untagged.mp3'), os.join_path(dir, 'z.mp3'))!
	os.cp(os.join_path(@VMODROOT, 'testdata', 'other.mp3'), os.join_path(dir, 'a.mp3'))!
	sync(path, [dir], false)!
	// a.mp3 and other.mp3 are of "Other". Without a tag there is no grouping
	// to rename, so a file that is gone is what can't be written.
	os.rm(other)!
	if _ := set_kind(path, groupings_kind, ['Other'], [SetArg{'name', 'Another'},
		SetArg{'loved', 'true'}]) {
		assert false
	}
	assert id3_text_frames(os.join_path(dir, 'a.mp3'))['TIT1'] == 'Another'
	assert first_column(path, 'SELECT grouping_name FROM groupings WHERE grouping_mix_count > 0 ORDER BY grouping_name')! == [
		'',
		'ASOT',
		'Another',
		'Other',
	]
	assert first_column(path, 'SELECT grouping_name FROM groupings WHERE grouping_loved')! == []string{}
}

fn test_where_clause() {
	assert where_clause("SELECT mix_id, mix_title FROM mixes\nWHERE mix_grouping = 'Colorcast'\nORDER BY mix_title") == "WHERE mix_grouping = 'Colorcast'"
	assert where_clause('SELECT mix_id FROM mixes ORDER BY mix_title') == 'WHERE true'
	assert where_clause('') == 'WHERE true'
	assert where_clause("WHERE title LIKE '%order by%' LIMIT 3") == "WHERE title LIKE '%order by%'"
	assert where_clause("select id from mixes where id in (select mix_id from tracks where artist = 'x' order by 1) group by id") == "where id in (select mix_id from tracks where artist = 'x' order by 1)"
	assert where_clause('SELECT mix_id FROM mixes WHERE "order" = 1 OFFSET 2 ROWS') == 'WHERE "order" = 1'
	assert where_clause('SELECT mix_id, nowhere FROM mixes') == 'WHERE true'
	assert is_everything('WHERE true')
	assert is_everything('SELECT mix_id FROM mixes')
	assert !is_everything('WHERE loved')
}

fn test_new_id() {
	mut ids := map[string]bool{}
	for prefix in [mix_id_prefix, tracklist_id_prefix, track_id_prefix, view_id_prefix] {
		id := new_id(prefix, mut ids)
		assert id.len == file_id_len && id.starts_with(prefix) && all_hex(id) && id in ids
	}
	// Each kind of ID has its own first digit.
	prefixes := [mix_id_prefix, tracklist_id_prefix, track_id_prefix, cover_id_prefix, view_id_prefix]
	for i, prefix in prefixes {
		assert prefix.len == 1 && all_hex(prefix) && prefix !in prefixes[i + 1..]
	}
}

fn test_settings() {
	path := new_test_db('settings')!
	defer {
		remove_db(path)
	}

	// A new database has the settings of MixNerd, and every field of a mix that
	// the edit page sets has a setting, which is enabled or not.
	settings := find_settings(path)!
	assert settings.len == 7 + tracklist_setting_fields().len * 2
	assert settings[0] == Setting{'root_dir', ''}
	assert settings[1] == Setting{'file_name', '\${mix_grouping}/\${mix_year}/\${mix_artist} - \${mix_title}'}
	assert settings[2] == Setting{'move_globs', ''}
	assert settings[3] == Setting{'remove_empty_dirs', 'false'}
	assert settings[4] == Setting{'cover_file', 'false'}
	assert settings[5] == Setting{'ignore_labels', ''}
	assert settings[6] == Setting{'comment_labels', '#\\d+'}
	assert settings[7] == Setting{'1001tracklists_grouping', '\${import_grouping}'}
	assert settings[8] == Setting{'1001tracklists_grouping_enabled', 'true'}
	assert settings.filter(it.name == '1001tracklists_composer')[0].value == ''
	assert settings.filter(it.name == '1001tracklists_composer_enabled')[0].value == 'false'
	assert tracklist_fields(settings).filter(it.enabled).map(it.field) == ['grouping', 'artist',
		'album_artist', 'title', 'album', 'date', 'genre', 'comment', 'cover', 'name', 'episode',
		'location', 'tracklist']

	// Disabling a field keeps what it would be set to.
	update_settings(path, [SetArg{'1001tracklists_title_enabled', 'no'},
		SetArg{'1001tracklists_composer', 'x'},
		SetArg{'1001tracklists_composer', 'Composer \${import_grouping}'},
		SetArg{'1001tracklists_composer_enabled', 'TRUE'}])!
	fields := tracklist_fields(find_settings(path)!)
	assert fields.filter(it.field == 'title')[0] == TracklistField{'title', '\${import_name}', false}
	assert fields.filter(it.field == 'composer')[0] == TracklistField{'composer', 'Composer \${import_grouping}', true}

	// Nothing is changed by what is wrong.
	for wrong in [SetArg{'1001tracklists_title', '\${nope}'}, SetArg{'1001tracklists_path', 'x'},
		SetArg{'1001tracklists_title_enabled', 'maybe'}, SetArg{'nope', 'x'},
		SetArg{'root_dir', 'Music'}, SetArg{'file_name', '\${source}'}, SetArg{'file_name', '/x'},
		SetArg{'file_name', ' '}] {
		if _ := update_settings(path, [
			SetArg{'1001tracklists_genre_enabled', 'false'},
			wrong,
		]) {
			assert false, wrong.field
		}
	}
	assert tracklist_fields(find_settings(path)!).filter(it.field == 'genre')[0].enabled

	// Each is listed as what sets it.
	assert setting_arg('1001tracklists_album_artist', '\${import_artist}') == "-set-1001tracklists-album-artist='\${import_artist}'"
	assert setting_arg('1001tracklists_composer_enabled', 'true') == '-set-1001tracklists-composer-enabled=true'
	assert setting_arg('1001tracklists_composer', '') == "-set-1001tracklists-composer=''"
	assert shown_command(settings_command(default_db_path, [
		SetArg{'1001tracklists_title', '\${import_date} \${import_name}'},
	])) == "turnip settings -set-1001tracklists-title='\${import_date} \${import_name}'"

	// The page has each field of a mix, which is checked if it is enabled, and
	// what it is set to either way.
	page := App{
		db_path: path
	}.settings_page(Tabs{}, map[string]string{}, '')
	assert page.body.contains('<form id="settings" method="post" action="/settings">')
	assert page.body.contains('<input type="checkbox" name="1001tracklists_title_enabled" data-setting="1001tracklists-title-enabled" data-initial="false">')
	assert page.body.contains('<input type="text" name="1001tracklists_title" value="\${import_name}" data-setting="1001tracklists-title" data-initial="\${import_name}" autocomplete="off">')
	assert page.body.contains('<input type="checkbox" name="1001tracklists_composer_enabled" data-setting="1001tracklists-composer-enabled" data-initial="true" checked>')
	assert page.body.contains('<div class="field off">')
	assert page.body.contains('<code>\${import_short_link}</code>')
	assert page.body.contains('<input type="text" id="file_name" name="file_name" value="\${mix_grouping}/\${mix_year}/\${mix_artist} - \${mix_title}" data-setting="file-name" data-initial="\${mix_grouping}/\${mix_year}/\${mix_artist} - \${mix_title}" autocomplete="off">')
	assert page.body.contains('<input type="text" id="root_dir" name="root_dir" value="" data-setting="root-dir" data-initial="" autocomplete="off">')

	// The root directory is a whole path, where ~ is the home directory.
	update_settings(path, [SetArg{'root_dir', '~/Mixes/'}])!
	assert find_settings(path)![0] == Setting{'root_dir', os.join_path(os.home_dir(), 'Mixes')}
	assert setting_arg('root_dir', '/Volumes/Music') == '-set-root-dir=/Volumes/Music'
}

fn test_organized_path() {
	template := default_file_name
	row := {
		'path':     '/in/x.MP3'
		'grouping': 'A State: of Trance'
		'date':     '2026-10-15'
		'artist':   'Armin / Friends'
		'title':    '  ASOT   1000 '
	}
	assert organized_path('/m', template, row) == '/m/A State- of Trance/2026/Armin - Friends - ASOT 1000.MP3'
	// What a mix doesn't have is left out, and without a name it keeps its own.
	assert organized_path('/m', template, {
		'path':  '/in/x.mp3'
		'title': 'T'
	}) == '/m/T.mp3'
	assert organized_path('/m', '\${mix_title}', {
		'path': '/in/x.mp3'
	}) == '/m/x.mp3'
	assert organized_path('/m', '\${mix_genre}/', {
		'path':  '/in/x.mp3'
		'genre': '..'
	}) == '/m/x.mp3'
	assert organized_path('/m', '\${mix_date} \${mix_title}', {
		'path':  '/x.mp3'
		'date':  '2026'
		'title': 'a'.repeat(300)
	}).len == '/m/'.len + max_path_part + '.mp3'.len

	assert check_root_dir('')! == ''
	assert check_root_dir('/a/b/../c/')! == '/a/c'
	if _ := check_root_dir('a') {
		assert false
	}
	check_file_name('\${mix_year}/\${mix_id}')!
	// A variable is a field of the view, such as mix_year, not year.
	if _ := check_file_name('\${year}') {
		assert false
	}

	// Only the name of the audio file of a cue sheet is changed.
	assert cue_with_file('REM x\r\nFILE "a b.mp3" MP3\r\n  TRACK 01 AUDIO\r\n', 'c.mp3') == 'REM x\r\nFILE "c.mp3" MP3\r\n  TRACK 01 AUDIO\r\n'
	assert cue_with_file('FILE a.mp3 WAVE\n', 'b "x".mp3') == 'FILE "b "x".mp3" WAVE\n'
}

fn test_sync_organize() {
	dir := audio_files('sync_organize', test_files)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	root := os.join_path(dir, 'Mixes')
	init_db(path)!
	update_settings(path, [SetArg{'root_dir', root}])!
	first := sync(path, [dir], false)!
	assert first.changed.len == 4
	// Only what a sync added or updated is moved (as sync -organize does).
	one := os.join_path(dir, 'asot-1.mp3')
	assert organize_files(path, [one], false)!.moved == 1
	assert !os.exists(one)
	assert first_column(path, "SELECT COUNT(*) FROM mixes WHERE mix_path LIKE '${root}%'")! == ['1']
	// A sync of what hasn't changed has nothing to move.
	assert sync(path, [dir], false)!.changed == []
}

fn test_move_lines() {
	// Where it goes starts at the same column as where it's from.
	lines := move_lines('[ 9/10]', Move{
		from:   '/in/a.mp3'
		to:     '/out/b.mp3'
		cue_to: '/out/b.cue'
	}).split('\n')
	assert lines == ['[ 9/10] /in/a.mp3 (with its cue sheet)', '     -> /out/b.mp3']
	assert lines[0].index('/in')? == lines[1].index('/out')?
	assert move_lines('moved', Move{ from: '/a', to: '/b' }) == 'moved /a\n   -> /b'
	// The other files that go with it, and the ones that don't.
	assert move_lines('moved', Move{
		from:   '/a'
		to:     '/b'
		others: [OtherMove{'/x/art.jpg', '/y/art.jpg'}]
		left:   ['notes.txt is not moved, /y/notes.txt already exists']
	}) == 'moved /a\n   -> /b\n   +  art.jpg\n   !  notes.txt is not moved, /y/notes.txt already exists'
}

fn test_move_file() {
	dir := os.join_path(os.temp_dir(), 'turnip_move_test_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	a := os.join_path(dir, 'a.mp3')
	b := os.join_path(dir, 'b.mp3')
	os.write_file(a, 'a')!
	os.write_file(b, 'b')!
	// A file is never replaced.
	if _ := move_file(a, b) {
		assert false
	} else {
		assert err.msg().contains('already exists')
	}
	assert os.read_file(b)! == 'b' && os.exists(a)
	// But a file can be moved to itself in another case, where that's the
	// same file.
	upper := os.join_path(dir, 'A.mp3')
	if same_file(a, upper) {
		move_file(a, upper)!
		assert os.read_file(upper)! == 'a'
	}
	assert !same_file(a, b)
}

fn test_organize_others() {
	dir := audio_files('organize_others', ['asot-1.mp3', 'asot-2.mp3'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	root := os.join_path(dir, 'Mixes')
	from := os.join_path(root, 'in')
	os.mkdir_all(os.join_path(from, 'sub'))!
	for file in ['asot-1.mp3', 'asot-2.mp3'] {
		os.mv(os.join_path(dir, file), os.join_path(from, file))!
	}
	os.write_file(os.join_path(from, 'art.jpg'), 'art')!
	os.write_file(os.join_path(from, 'notes.txt'), 'notes')!
	os.write_file(os.join_path(from, 'asot-1.jpg'), 'one')!
	// The cue sheet of a mix, and one that isn't of a mix that is synced.
	cue := 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "One"\n    INDEX 01 00:00:00\n'
	os.write_file(os.join_path(from, 'asot-1.cue'), cue)!
	stray := cue.replace('asot-1.mp3', 'unsynced.mp3')
	os.write_file(os.join_path(from, 'stray.cue'), stray)!
	os.mkdir_all(os.join_path(root, 'Someone'))!
	os.write_file(os.join_path(root, 'Someone', 'notes.txt'), 'kept')!
	init_db(path)!
	sync(path, [from], false)!

	// Nothing else is moved at first, and a glob is of one folder.
	if _ := update_settings(path, [SetArg{'move_globs', 'a/*.jpg'}]) {
		assert false
	}
	update_settings(path, [SetArg{'root_dir', root},
		SetArg{'file_name', '\${mix_artist}/\${mix_title}'}])!
	assert plan_organize(path, mixes_kind.cli_query())!.moves.all(it.others.len == 0)

	// With "*", a mix that leaves a folder that other mixes stay in only takes
	// what is named as it is, and the last to leave takes the rest of the
	// folder (such as its cover.jpg). Never the other mix, a folder, or where
	// a file already is.
	update_settings(path, [SetArg{'move_globs', '*'}])!
	moves := plan_organize(path, mixes_kind.cli_query())!.moves
	assert moves.map(it.others.map(os.file_name(it.from))) == [['asot-1.jpg'], ['art.jpg']]
	assert moves[0].others[0].to == os.join_path(root, 'Armin', 'asot-1.jpg')
	assert moves[1].left == ['notes.txt is not moved, ${os.join_path(root, 'Someone', 'notes.txt')} already exists']
	// Only one of them leaves, so it's only what is named as it is.
	one := plan_organize(path, mixes_kind.command_query(["WHERE mix_artist = 'Someone'"]))!.moves
	assert one.map(it.others.len) == [0]
	assert organize(path, mixes_kind.cli_query(), false)!.moved == 2
	assert os.read_file(os.join_path(root, 'Armin', 'asot-1.jpg'))! == 'one'
	assert os.read_file(os.join_path(root, 'Someone', 'art.jpg'))! == 'art'
	assert os.read_file(os.join_path(root, 'Someone', 'notes.txt'))! == 'kept'
	assert os.read_file(os.join_path(from, 'notes.txt'))! == 'notes'
	assert os.exists(os.join_path(root, 'Someone', 'ASOT 2.mp3'))
	// The cue sheet of the mix is moved with it, and written again for its new
	// name, and no other cue sheet is moved.
	assert moves[0].cue_to == os.join_path(root, 'Armin', 'ASOT 1.cue')
	assert os.read_file(moves[0].cue_to)!.contains('FILE "ASOT 1.mp3" MP3')
	assert !os.exists(os.join_path(root, 'Armin', 'asot-1.cue'))
	assert os.read_file(os.join_path(from, 'stray.cue'))! == stray
	// A mix that is already where it goes has its cue sheet written again as
	// turnip writes it.
	os.write_file(moves[0].cue_to, cue.replace('asot-1.mp3', 'ASOT 1.mp3'))!
	assert organize(path, mixes_kind.cli_query(), true)!.unchanged == 2
	assert !os.read_file(moves[0].cue_to)!.starts_with(generated_by)
	assert organize(path, mixes_kind.cli_query(), false)! == OrganizeStats{
		unchanged: 2
	}
	assert os.read_file(moves[0].cue_to)!.starts_with(generated_by + '\n')
	// The folder that is left is kept, as empty folders are only removed when
	// that's set.
	mut left := os.ls(from)!
	left.sort()
	assert left == ['notes.txt', 'stray.cue', 'sub']
	os.rm(os.join_path(from, 'notes.txt'))!
	os.rm(os.join_path(from, 'stray.cue'))!
	os.rmdir(os.join_path(from, 'sub'))!
	assert os.is_dir(from)
	assert remove_empty_dirs(os.join_path(from), root) == [from]
	assert os.is_dir(root)
}

fn test_organize() {
	dir := audio_files('organize', test_files)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	root := os.join_path(dir, 'Mixes')
	os.mkdir_all(os.join_path(root, 'old', 'deeper'))!
	os.mv(os.join_path(dir, 'other.mp3'), os.join_path(root, 'old', 'deeper', 'other.mp3'))!
	os.write_file(os.join_path(dir, 'asot-1.cue'), 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "One"\n    INDEX 01 00:00:00\n')!
	init_db(path)!
	sync(path, [dir], false)!
	// The views of the app are counted again after it.
	mut counted := open_db(path)!
	views := read_views(mut counted)!
	counted.close()
	for view in views {
		n := view.row_count or { -1 }
		assert n.str() == first_column(path, 'SELECT COUNT(*) FROM ${view.kind}')![0]
	}
	one := os.join_path(dir, 'asot-1.mp3')
	id := first_column(path, 'SELECT mix_id FROM mixes WHERE mix_path = ${sql_text(one)}')![0]
	// A mix that a sync adds is named its title without a date.
	title_of := first_column(path, 'SELECT mix_title FROM mixes WHERE mix_id = ${sql_text(id)}')![0]
	assert first_column(path, 'SELECT mix_name FROM mixes WHERE mix_id = ${sql_text(id)}')![0] == title_without_date(title_of)
	// The name of a mix only exists in the database, which a sync keeps, and
	// it's what the mix is shown as.
	set_mixes(path, [id], [SetArg{'name', 'Show 1: Guest Mix'}])!
	sync(path, [dir], true)!
	assert row_of(path, 'SELECT mix_name, mix_display_name FROM mixes WHERE mix_id = ${sql_text(id)}')! == [
		'Show 1: Guest Mix',
		'Show 1: Guest Mix',
	]
	assert first_column(path, 'SELECT DISTINCT mix_display_name FROM tracklists WHERE mix_id = ${sql_text(id)}')! == [
		'Show 1: Guest Mix',
	]
	set_mixes(path, [id], [SetArg{'listened', 'true'}])!
	paths := fn [path] () []string {
		return first_column(path, 'SELECT mix_path FROM mixes ORDER BY mix_path') or { panic(err) }
	}
	before := paths()

	// Nothing is moved without a root directory, or in a dry run. A sync
	// without a path is of the root directory, so it needs one too.
	if _ := organize(path, mixes_kind.cli_query(), false) {
		assert false
	}
	if _ := sync_paths(path, []) {
		assert false
	} else {
		assert err.msg().contains('turnip settings -set-root-dir=')
	}
	assert sync_paths(path, ['a', 'b'])! == ['a', 'b']
	assert first_column(path, "SELECT COUNT(*) FROM mixes WHERE mix_new_path <> ''")! == ['0']
	update_settings(path, [SetArg{'root_dir', root}, SetArg{'remove_empty_dirs', 'true'}])!
	assert sync_paths(path, [])! == [root]
	assert organize(path, mixes_kind.cli_query(), true)! == OrganizeStats{}
	assert paths() == before
	// Where each would go is known once the root directory is set, and again
	// when the file name is changed.
	assert first_column(path, 'SELECT mix_new_path FROM mixes WHERE mix_id = ${sql_text(id)}')! == [
		os.join_path(root, 'ASOT', '2026', 'Armin - ASOT 1.mp3'),
	]
	update_settings(path, [SetArg{'file_name', '\${mix_artist}'}])!
	assert first_column(path, 'SELECT mix_new_path FROM mixes WHERE mix_id = ${sql_text(id)}')! == [
		os.join_path(root, 'Armin.mp3'),
	]
	update_settings(path, [SetArg{'file_name', default_file_name}])!

	// The app shows where they would go, and moves nothing until it's run.
	app := App{
		db_path: path
	}
	tabs := Tabs{}
	page := app.organize_page(tabs, 'WHERE mix_id = ${sql_text(id)}', '/views/x', '').body
	assert page.contains('1 of 1 mix to move into')
	assert page.contains('<td>ASOT/2026/Armin - ASOT 1.mp3</td>')
	assert page.contains('<button type="submit" id="save">Organize</button>')
	assert page.contains(esc(shown_command(organize_command(path, 'WHERE mix_id = ${sql_text(id)}'))))
	assert paths() == before

	// A query is only what it lists.
	assert organize(path, mixes_kind.command_query(['WHERE mix_id = ${sql_text(id)}']), false)! == OrganizeStats{
		moved: 1
	}
	moved := os.join_path(root, 'ASOT', '2026', 'Armin - ASOT 1.mp3')
	cue := moved.all_before_last('.') + '.cue'
	assert os.exists(moved) && !os.exists(one) && !os.exists(os.join_path(dir, 'asot-1.cue'))
	// It's written again as turnip writes it, with its new FILE.
	moved_cue := os.read_file(cue)!
	assert moved_cue.starts_with(generated_by + '\n')
	assert moved_cue.contains('\nFILE "Armin - ASOT 1.mp3" MP3\n')
	assert moved_cue.contains('    TITLE "One"\n')
	assert first_column(path, 'SELECT mix_cue_path FROM mixes WHERE mix_id = ${sql_text(id)}')! == [cue]
	assert first_column(path, 'SELECT mix_path FROM tracklists')! == [moved]
	assert first_column(path, 'SELECT path FROM listened')! == [moved]

	// The rest, where asot-2 goes in the directory of its grouping in another
	// case, and the directories that they leave empty in the root directory
	// are removed.
	stats := organize(path, mixes_kind.cli_query(), false)!
	assert stats == OrganizeStats{
		moved:     3
		unchanged: 1
	}
	assert paths() == [
		moved,
		os.join_path(root, 'ASOT', 'Someone - ASOT 2.mp3'),
		os.join_path(root, 'Other', 'Someone - Other.mp3'),
		os.join_path(root, 'untagged.mp3'),
	]
	assert !os.exists(os.join_path(root, 'old'))
	assert organize(path, mixes_kind.cli_query(), false)! == OrganizeStats{
		unchanged: 4
	}
	// sync finds them where the database says they are.
	assert sync(path, [root], false)!.unchanged == 4

	// What would go where a file is (or where another goes) is skipped.
	os.cp(os.join_path(@VMODROOT, 'testdata', 'other.mp3'), os.join_path(dir, 'a.mp3'))!
	os.cp(os.join_path(@VMODROOT, 'testdata', 'other.mp3'), os.join_path(dir, 'b.mp3'))!
	sync(path, [dir], false)!
	update_settings(path, [SetArg{'file_name', '\${mix_artist}'}])!
	assert organize(path, mixes_kind.command_query(["WHERE mix_grouping = 'Other'"]), false)! == OrganizeStats{
		moved:   1
		skipped: 2
	}
	assert os.exists(os.join_path(dir, 'a.mp3')) && os.exists(os.join_path(dir, 'b.mp3'))
	assert os.exists(os.join_path(root, 'Someone.mp3'))

	// Setting fields only moves the files with organize, after each is set.
	a := os.join_path(dir, 'a.mp3')
	a_id := first_column(path, 'SELECT mix_id FROM mixes WHERE mix_path = ${sql_text(a)}')![0]
	set_mixes(path, [a_id], [SetArg{'artist', 'A'}])!
	assert os.exists(a)
	set_mixes(path, [a_id], [SetArg{'artist', 'B'}], organize: true)!
	assert !os.exists(a)
	assert first_column(path, 'SELECT mix_artist, mix_path FROM mixes WHERE mix_id = ${sql_text(a_id)}')! == [
		'B',
	]
	assert first_column(path, 'SELECT mix_path FROM mixes WHERE mix_id = ${sql_text(a_id)}')! == [
		os.join_path(root, 'B.mp3'),
	]
	// A name is set in the files, which are then moved.
	assert set_kind(path, artists_kind, ['B'], [SetArg{'name', 'C'}], organize: true)! == ['C']
	assert os.exists(os.join_path(root, 'C.mp3'))
	// It fails when a file can't be moved, which was set.
	b := os.join_path(dir, 'b.mp3')
	b_id := first_column(path, 'SELECT mix_id FROM mixes WHERE mix_path = ${sql_text(b)}')![0]
	if _ := set_mixes(path, [b_id], [SetArg{'artist', 'C'}], organize: true) {
		assert false
	}
	assert os.exists(b)
	assert first_column(path, 'SELECT mix_artist FROM mixes WHERE mix_id = ${sql_text(b_id)}')! == ['C']
	// Or without a root directory, where nothing is set.
	update_settings(path, [SetArg{'root_dir', ''}])!
	if _ := set_mixes(path, [b_id], [SetArg{'artist', 'D'}], organize: true) {
		assert false
	}
	assert first_column(path, 'SELECT mix_artist FROM mixes WHERE mix_id = ${sql_text(b_id)}')! == ['C']
}

fn test_command_args() {
	// The flags that are true or false can be after the query, which would
	// otherwise be part of it.
	assert command_args(['turnip', 'organize', 'WHERE x', '-dry-run']) == ['turnip', 'organize',
		'--dry-run', 'WHERE x']
	assert command_args(['turnip', 'mixes', '--db', 'a', 'WHERE x', '--organize', '-help']) == [
		'turnip',
		'mixes',
		'--organize',
		'--db',
		'a',
		'WHERE x',
		'--help',
	]
	assert command_args(['turnip', '-dry-run']) == ['turnip', '-dry-run']
	// A flag with a value can have one dash too, and stays where it is.
	assert command_args(['turnip', 'app', '-port', '8081', '-host=0.0.0.0', '--db', 'a']) == [
		'turnip',
		'app',
		'--port',
		'8081',
		'--host=0.0.0.0',
		'--db',
		'a',
	]
	assert command_args(['turnip', 'views', '-add', 'mixes']) == ['turnip', 'views', '--add', 'mixes']
	assert command_args(['turnip', 'mixes', '---organize']) == ['turnip', 'mixes', '---organize']
}

fn test_tracklist_text() {
	lines := [
		TrackLine{
			start:  0
			artist: 'Armin van Buuren'
			title:  'Intro'
		},
		TrackLine{
			artist:  'Above - Beyond'
			title:   'Sun & Moon'
			version: 'Original Mix'
			label:   'Anjunabeats'
			comment: 'Tune of the Week'
		},
		TrackLine{
			start: 3723.9
		},
		TrackLine{
			start:   60
			artist:  '4. Strings'
			title:   'Day Time (Live)'
			version: 'A (B) Mix'
			label:   'Odd]'
		},
		TrackLine{
			artist:  '[Bracket]'
			title:   'C:\\Path {x}'
			comment: 'a {b'
		},
	]
	text := format_tracklist(lines)
	assert text.split_into_lines() == [
		'[00:00:00] 1. Armin van Buuren - Intro',
		'2. Above \\- Beyond - Sun & Moon (Original Mix) [Anjunabeats] {Tune of the Week}',
		'[01:02:03] 3. ID - ID',
		'[00:01:00] 4. \\4. Strings - Day Time (Live\\) (A (B) Mix) [Odd\\]]',
		'5. \\[Bracket] - C:\\\\Path {x\\} {a \\{b}',
	]
	// What is written is what is read, apart from the time of 01:02:03.9.
	mut want := lines.clone()
	want[2].start = 3723
	assert parse_tracklist(text)! == want

	// The number is only to read it, and spaces and empty lines are nothing.
	assert parse_tracklist('  [1:02:03]  12.  A - B - C  \n\n B - C (D) [E] {F}\n')! == [
		TrackLine{
			start:  3723
			artist: 'A'
			title:  'B - C'
		},
		TrackLine{
			artist:  'B'
			title:   'C'
			version: 'D'
			label:   'E'
			comment: 'F'
		},
	]
	assert parse_tracklist('A-B - C-D')! == [TrackLine{
		artist: 'A-B'
		title:  'C-D'
	}]
	// Only the last parentheses are the version, and only at the end.
	assert parse_tracklist('A - B (C) (D)')![0].title == 'B (C)'
	assert parse_tracklist('A - (Untitled)')![0].title == '(Untitled)'
	assert parse_tracklist('A - B [L] (V)')![0] == TrackLine{
		artist:  'A'
		title:   'B [L]'
		version: 'V'
	}
	assert parse_tracklist('[Live] A - B')![0].artist == '[Live] A'
	assert parse_tracklist('')! == []

	for wrong, problem in {
		'A - B\nNo separator': 'line 2: there is no " - "'
		'A \\- B':             'line 1: there is no " - "'
		'[1:2:3] A - B':       'line 1: "1:2:3" is not a time'
		'[0:60] A - B':        'line 1: "0:60" is not a time'
		'A - B)':              'line 1: the ")" at the end has no "("'
		' - B':                'line 1: there is no " - "'
	} {
		parse_tracklist(wrong) or {
			assert err.msg().starts_with(problem), wrong
			continue
		}
		assert false, wrong
	}

	assert format_hms(0) == '00:00:00'
	assert format_hms(36000.5) == '10:00:00'
	assert parse_hms('62:03')! == 3723
}

fn test_estimate_starts() {
	// As MixNerd: between the times that are known, before the first (from
	// 0) and after the last (to the end), and a first track at 0 is known.
	for starts, want in {
		'-1,-1,-1':        '0,1200~,2400~'
		'-1':              '0'
		'100,300,600':     '100,300,600'
		'-1,-1,600':       '0,300~,600'
		'0,-1,-1,600':     '0,200~,400~,600'
		'0,-1,-1':         '0,1200~,2400~'
		'0,600,-1,600,-1': '0,600,660~,600,2100~'
		'':                ''
	} {
		got, estimated := estimate_starts(if starts == '' {
			[]f64{}
		} else {
			starts.split(',').map(it.f64())
		},
			3600)
		mut shown := []string{}
		for i, start in got {
			shown << '${int(start)}${if estimated[i] { '~' } else { '' }}'
		}
		assert shown.join(',') == want, starts
	}
}

fn test_cue_with_tracks() {
	lines := parse_tracklist('[00:00:00] 1. A - B (V) [L] {C}\n2. ID - ID\n[00:30:00] 3. D - E')!
	cue := cue_with_tracks('', 'mix.mp3', CueMix{
		artist: 'Artist "X"'
		title:  'Title'
	}, 3600, lines, '2026-12-06T00:00:00Z')!
	assert cue == 'REM Generated by https://github.com/elliotchance/turnip
REM Generated on 2026-12-06T00:00:00Z
PERFORMER "Artist \'X\'"
TITLE "Title"
FILE "mix.mp3" MP3
  TRACK 01 AUDIO
    TITLE "B (V) [L] {C}"
    REM LABEL "L"
    REM COMMENT "C"
    PERFORMER "A"
    INDEX 01 00:00:00
  TRACK 02 AUDIO
    TITLE "ID"
    PERFORMER "ID"
    REM ESTIMATED
    INDEX 01 15:00:00
  TRACK 03 AUDIO
    TITLE "E"
    PERFORMER "D"
    INDEX 01 30:00:00
'
	// It's read back as it was written.
	files := parse_cue(cue)!
	assert files.len == 1 && files[0].name == 'mix.mp3'
	assert files[0].tracks.map(it.estimated) == [false, true, false]
	assert files[0].tracks.map(it.start) == [0.0, 900, 1800]
	assert files[0].tracks[0].label == 'L' && files[0].tracks[0].comment == 'C'

	// What a cue sheet has before its tracks is kept, but what it has of the
	// mix is from its tags (and none of what the mix doesn't have).
	again := cue_with_tracks('REM Generated by https://github.com/elliotchance/MixNerd\r\nREM GENRE Trance\r\nREM DATE 2010\r\nREM COMMENT "Kept"\r\nPERFORMER "Old"\r\nTITLE "Old"\r\nFILE "old.mp3" MP3\r\n  TRACK 01 AUDIO\r\n    INDEX 01 00:00:00\r\n',
		'new.mp3', CueMix{
			artist: 'A'
			title:  'T'
			date:   '2011-02-03'
			genre:  'House'
		}, 60, [], 'now')!
	assert again == 'REM Generated by https://github.com/elliotchance/turnip\nREM Generated on now\nREM GENRE "House"\nREM DATE "2011-02-03"\nPERFORMER "A"\nTITLE "T"\nREM COMMENT "Kept"\nFILE "old.mp3" MP3\n'
	assert cue_with_tracks('REM DATE 2010\nPERFORMER "Old"\nFILE "a.mp3" MP3\n', 'a.mp3',
		CueMix{}, 60, [], 'now')! == 'REM Generated by https://github.com/elliotchance/turnip\nREM Generated on now\nFILE "a.mp3" MP3\n'
	parsed_mix := parse_cue(again)!
	assert parsed_mix[0].name == 'old.mp3'
	// The addresses of the mix are in place of the ones it had, and those of a
	// track are under it.
	with_urls := cue_with_tracks('REM URL "https://old.example"\nREM DATE 2010\nFILE "a.mp3" MP3\n',
		'a.mp3', CueMix{
			urls: ['https://new.example']
		}, 60, [TrackLine{
			artist: 'A'
			title:  'T'
			urls:   ['https://t.example']
		}], 'now')!
	assert with_urls.starts_with('REM Generated by https://github.com/elliotchance/turnip\nREM Generated on now\nREM URL "https://new.example"\nFILE "a.mp3" MP3\n')
	assert with_urls.contains('    REM URL "https://t.example"\n')
	parsed := parse_cue(with_urls)!
	assert parsed[0].urls == ['https://new.example'] && parsed[0].tracks[0].urls == ['https://t.example']
	// It knows that turnip wrote it, and several labels are together.
	assert parsed[0].generated && !parse_cue('FILE "a.mp3" MP3\n')![0].generated
	assert parse_cue('FILE "a.mp3" MP3\n  TRACK 01 AUDIO\n    REM LABEL "A"\n    REM LABEL "B"\n')![0].tracks[0].label == 'A / B'
	assert cue_with_tracks('', 'a.flac', CueMix{}, 60, [], 'now')!.contains('FILE "a.flac" WAVE')
	if _ := cue_with_tracks('FILE a.wav WAVE\nTRACK 01 AUDIO\nFILE b.wav WAVE\n', 'a.wav',
		CueMix{}, 60, [], 'now') {
		assert false
	}
	// A value of several lines is a REM for each (or one line where there is
	// only one), and a comment is read back as it was.
	several := cue_with_tracks('', 'a.mp3', CueMix{
		title: 'One\r\nTwo'
		genre: 'House\nTechno'
	}, 60, [TrackLine{
		artist:  'A'
		title:   'T'
		comment: 'First line\r\n\r\nThird "line"\n'
	}], 'now')!
	assert several.contains('\nREM GENRE "House"\nREM GENRE "Techno"\n')
	assert several.contains('\nTITLE "One Two"\n')
	assert several.contains('    REM COMMENT "First line"\n    REM COMMENT ""\n    REM COMMENT "Third \'line\'"\n')
	assert several.contains('    TITLE "T {First line  Third \'line\'}"\n')
	assert parse_cue(several)![0].tracks[0].comment == "First line\n\nThird 'line'"
	assert cue_index_time(61.5) == '01:01:38'
}

fn test_set_tracklist() {
	dir := audio_files('tracklist', ['asot-1.mp3', 'other.mp3'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	init_db(path)!
	os.write_file(os.join_path(dir, 'other.cue'), 'REM GENRE House\nREM COMMENT "Kept"\nFILE "other.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "Old [L] {C}"\n    PERFORMER "X"\n    INDEX 01 00:00:00\n')!
	sync(path, [dir], false)!
	ids := first_column(path, 'SELECT mix_id FROM mixes ORDER BY mix_path')!
	tracklist := fn [path] (id string) string {
		return first_column(path, 'SELECT mix_tracklist FROM mixes WHERE mix_id = ${sql_text(id)}') or {
			panic(err)
		}[0]
	}
	// The label and the comment of an old cue sheet are in its title.
	assert tracklist(ids[1]) == '[00:00:00] 1. X - Old [L] {C}'
	// The label of a track is a label.
	assert first_column(path, "SELECT label_track_count FROM labels WHERE label_name = 'L'")! == ['1']

	// A mix without a cue sheet gets one next to it, with the same name.
	text := '[00:00:00] 1. A - B (V) [L] {C}\n7. ID - ID'
	set_mixes(path, [ids[0]], [SetArg{'tracklist', text}])!
	cue := os.join_path(dir, 'asot-1.cue')
	assert os.read_file(cue)!.starts_with('REM Generated by https://github.com/elliotchance/turnip\nREM Generated on ')
	assert os.read_file(cue)!.contains('\nPERFORMER "Armin"\nTITLE "ASOT 1"\nFILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n')
	assert tracklist(ids[0]) == '[00:00:00] 1. A - B (V) [L] {C}\n2. ID - ID'
	assert first_column(path, 'SELECT mix_cue_path FROM mixes WHERE mix_id = ${sql_text(ids[0])}')! == [
		cue,
	]
	// The label is of the track.
	labels := fn [path] () []string {
		return first_column(path, "SELECT track_labels FROM tracks WHERE track_artist = 'A' AND track_title = 'B'") or {
			panic(err)
		}
	}
	assert labels() == ['L']
	assert first_column(path, "SELECT tracklist_estimated FROM tracklists WHERE tracklist_track_number = 2 AND mix_path LIKE '%asot-1.mp3'")! == [
		'true',
	]
	// The label and the comment can be in either order, but are written with
	// the label first.
	set_mixes(path, [ids[0]], [SetArg{'tracklist', '[00:00:00] 1. A - B (V) {C} [L]\n7. ID - ID'}])!
	assert tracklist(ids[0]) == '[00:00:00] 1. A - B (V) [L] {C}\n2. ID - ID'
	// What is set is what it is after it, and a sync reads the same.
	set_mixes(path, [ids[0]], [SetArg{'tracklist', tracklist(ids[0])}])!
	assert tracklist(ids[0]) == '[00:00:00] 1. A - B (V) [L] {C}\n2. ID - ID'
	sync(path, [dir], true)!
	assert tracklist(ids[0]) == '[00:00:00] 1. A - B (V) [L] {C}\n2. ID - ID'

	// A track has a set of labels: several are written with " / " between
	// them, each is added once whatever its case, and one is never removed.
	set_mixes(path, [ids[0]], [SetArg{'tracklist', '[00:00:00] 1. A - B (V) [M / l] {C}\n2. ID - ID'}])!
	assert tracklist(ids[0]) == '[00:00:00] 1. A - B (V) [M / l] {C}\n2. ID - ID'
	assert labels() == ['L / M']
	set_mixes(path, [ids[0]], [SetArg{'tracklist', '[00:00:00] 1. A - B (V)\n2. ID - ID'}])!
	sync(path, [dir], true)!
	assert labels() == ['L / M']
	assert first_column(path, "SELECT label_name, label_track_count FROM labels WHERE label_name IN ('L', 'M') ORDER BY label_name")! == [
		'L',
		'M',
	]
	// L is of the track of the other mix too.
	assert run_query(path, "SELECT label_track_count FROM labels WHERE label_name IN ('L', 'M') ORDER BY label_name")!.rows.map(it[0].text) == [
		'2',
		'1',
	]
	assert split_labels(' DRUMCODE / ARMADA /  / ARMIND (ARMADA) ') == ['DRUMCODE', 'ARMADA',
		'ARMIND (ARMADA)']

	// An existing cue sheet keeps what is before its tracks (but what it has
	// of the mix is from its tags), and an empty tracklist has no tracks.
	set_mixes(path, [ids[1]], [SetArg{'tracklist', ''}])!
	other_cue := os.read_file(os.join_path(dir, 'other.cue'))!
	assert other_cue.ends_with('\nREM COMMENT "Kept"\nFILE "other.mp3" MP3\n')
	assert !other_cue.contains('REM GENRE House')
	// Setting a tag that a cue sheet has writes it.
	set_mixes(path, [ids[1]], [SetArg{'genre', 'Techno'}, SetArg{'date', '2020-01-02'},
		SetArg{'title', 'New Title'}])!
	other_tags := os.read_file(os.join_path(dir, 'other.cue'))!
	assert other_tags.contains('\nREM GENRE "Techno"\nREM DATE "2020-01-02"\n')
	assert other_tags.contains('\nTITLE "New Title"\nREM COMMENT "Kept"\n')
	assert tracklist(ids[1]) == ''
	assert first_column(path, 'SELECT mix_track_count FROM mixes WHERE mix_id = ${sql_text(ids[1])}')! == [
		'0',
	]

	// Nothing is changed by a tracklist that is wrong.
	if _ := set_mixes(path, ids, [SetArg{'title', 'New'}, SetArg{'tracklist', 'nope'}]) {
		assert false
	}
	assert first_column(path, "SELECT mix_title FROM mixes WHERE mix_title = 'New'")! == []string{}
}

fn test_migrations() {
	path := new_test_db('migrations')!
	defer {
		remove_db(path)
	}
	// A new database has had every migration.
	mut db := open_db(path)!
	assert db_version(mut db)! == migrations().len
	db.close()

	// One that has had none of them has them when it's opened.
	old := os.join_path(os.temp_dir(), 'turnip_old_test_${os.getpid()}.turnip')
	remove_db(old)
	defer {
		remove_db(old)
	}
	mut raw := vsql.open(old)!
	raw.query('CREATE TABLE turnip (version INTEGER NOT NULL, PRIMARY KEY (version))')!
	raw.query('INSERT INTO turnip (version) VALUES (0)')!
	raw.close()
	assert first_column(old, 'SELECT COUNT(*) FROM mixes')! == ['0']
	assert first_column(old, 'SELECT COUNT(*) FROM views')!.len == 1
	mut again := open_db(old)!
	assert db_version(mut again)! == migrations().len
	again.query('UPDATE turnip SET version = 999')!
	again.close()

	// One whose views aren't the ones of this turnip (here, without a hash of
	// them) has them made again.
	v1 := os.join_path(os.temp_dir(), 'turnip_v1_test_${os.getpid()}.turnip')
	remove_db(v1)
	defer {
		remove_db(v1)
	}
	mut first := vsql.open(v1)!
	first.query('CREATE TABLE turnip (version INTEGER NOT NULL, PRIMARY KEY (version))')!
	first.query('INSERT INTO turnip (version) VALUES (1)')!
	migration_1(mut first)!
	for kind in kinds {
		first.query('CREATE VIEW ${kind.name} AS SELECT 1 AS x FROM settings')!
	}
	first.query("INSERT INTO mixes_data (path, title) VALUES ('/a.mp3', 'A')")!
	first.close()
	assert row_of(v1, 'SELECT mix_name, mix_display_name FROM mixes')! == ['', 'A']
	mut upgraded := open_db(v1)!
	assert db_version(mut upgraded)! == migrations().len
	upgraded.close()
	// The views are made again when they aren't what this turnip has.
	mut stale := open_db(v1)!
	stale.query("UPDATE turnip_views SET hash = 'old'")!
	stale.query('DROP VIEW artists')!
	stale.query('CREATE VIEW artists AS SELECT 1 AS x FROM settings')!
	stale.close()
	assert first_column(v1, 'SELECT hash FROM turnip_views')! == [views_hash()]
	assert first_column(v1, 'SELECT COUNT(*) FROM artists WHERE artist_mix_count = 0')! == ['0']

	// A newer one, and what isn't a database of turnip, are refused.
	open_db(old) or { assert err.msg().contains('newer version of turnip') }
	if _ := open_db(old) {
		assert false
	}
	other := os.join_path(os.temp_dir(), 'turnip_other_test_${os.getpid()}.turnip')
	remove_db(other)
	defer {
		remove_db(other)
	}
	mut plain := vsql.open(other)!
	plain.query('CREATE TABLE t (x INTEGER)')!
	plain.close()
	open_db(other) or { assert err.msg().contains('is not a database of turnip') }
	if _ := open_db(other) {
		assert false
	}
}

fn test_added_and_modified() {
	path := library_db('stamps')!
	defer {
		remove_db(path)
	}
	for kind in kinds {
		times := run_query(path, 'SELECT ${kind.column('added_time')}, ${kind.column('modified_time')} FROM ${kind.name}')!
		assert times.rows.len > 0, kind.name
		for row in times.rows {
			// The local date and time, which is in order as text.
			assert row[0].text.len == 19 && row[0].text[4] == `-` && row[0].text[10] == ` `, kind.name
			assert row[1].text >= row[0].text, kind.name
		}
	}

	// What is changed is modified, and nothing else is.
	mut db := open_db(path)!
	db.query("UPDATE artists_data SET added_time = TIMESTAMP '2020-01-01 00:00:00+00:00', modified_time = TIMESTAMP '2020-01-01 00:00:00+00:00'")!
	db.close()
	set_kind(path, artists_kind, ['Nobody'], [SetArg{'loved', 'true'}])!
	stamps := run_query(path, 'SELECT artist_name, artist_added_time, artist_modified_time FROM artists ORDER BY artist_name')!
	for row in stamps.rows {
		assert row[1].text.starts_with('20') && row[1].text < '2020-01-02', row[0].text
		if row[0].text == 'Nobody' {
			assert row[2].text > '2026'
		} else {
			assert row[2].text < '2020-01-02', row[0].text
		}
	}
	assert first_column(path, "SELECT artist_name FROM artists WHERE artist_modified_time >= '2026'")! == ['Nobody']
}

fn test_file_name_preview() {
	// It's of what is typed, without saving it, and of examples rather than
	// the mixes of the library.
	preview := file_name_preview('/Mixes', '\${mix_grouping}/\${mix_year}/\${mix_artist} - \${mix_title}')
	assert preview.contains('Into /Mixes.')
	assert preview.contains('<td>Weekly Show/2024/DJ Example - Weekly Show 250.mp3</td>')
	// A directory that is empty is left out.
	assert preview.contains('<td>2023/The Example Duo - Sunrise Set.flac</td>')
	assert preview.contains('<td>Guest Mixes/Somebody - Guest Mix.m4a</td>')
	assert preview.contains('<td>Untitled Mix.mp3</td>')
	assert !preview.contains('Artist A / Artist B -')
	assert file_name_preview('', '\${mix_title}').contains('The root directory is not set')
	// The name of a mix can be in it.
	check_file_name('\${mix_grouping}/\${mix_name}')!
	assert file_name_preview('', '\${mix_name}').contains('<td>Weekly Show 250- Guest Mix.mp3</td>')
	assert file_name_preview('', '').contains('class="problem"')
	assert file_name_preview('relative', '\${mix_title}').contains('class="problem"')
}

fn test_kind_row_counts() {
	dir := audio_files('row_counts', test_files)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	os.write_file(os.join_path(dir, 'asot-1.cue'), 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "One [Armada]"\n    PERFORMER "X"\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    TITLE "Two"\n    PERFORMER "Y"\n    INDEX 01 00:01:00\n')!
	init_db(path)!
	sync(path, [dir], false)!

	// Each is how many rows its view has, which is every kind.
	mut db := open_db(path)!
	defer {
		db.close()
	}
	for kind in kinds {
		mut n := 0
		for _ in db.query(quote_names(kind.view_query('')))! {
			n++
		}
		assert n > 0, kind.name
		assert kind_row_count(mut db, kind.name)? == n, kind.name
	}
	assert view_is_all_rows('')
	assert view_is_all_rows(' ORDER BY mix_title')
	assert !view_is_all_rows('WHERE mix_loved')
	assert !view_is_all_rows('ORDER BY mix_title LIMIT 5')
	assert !view_is_all_rows('SELECT * FROM mixes')
}

fn test_sync_skips_unchanged_cues() {
	dir := audio_files('cues', test_files)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	cue := os.join_path(dir, 'asot-1.cue')
	os.write_file(cue, 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "One"\n    INDEX 01 00:00:00\n')!
	init_db(path)!

	first := sync(path, [dir], false)!
	assert first.cues == 1 && first.cues_unchanged == 0
	// A cue sheet that hasn't changed isn't loaded again.
	again := sync(path, [dir], false)!
	assert again.cues == 0 && again.cues_unchanged == 1
	assert sync_with(path, [dir], SyncOptions{ dry_run: true })!.cues_unchanged == 1
	// But it is when it's changed, which is its modified time.
	os.write_file(cue, 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "Two"\n    INDEX 01 00:00:00\n')!
	// (A time is in seconds, so it's moved on for a change in the same one.)
	written := os.stat(cue)!
	os.utime(cue, int(written.atime), int(written.mtime + 5))!
	assert sync(path, [dir], false)!.cues == 1
	assert first_column(path, 'SELECT track_title FROM tracklists')! == ['Two']
	assert sync(path, [dir], false)!.cues == 0
	stat := os.stat(cue)!
	os.utime(cue, int(stat.atime), int(stat.mtime + 10))!
	assert sync(path, [dir], false)!.cues == 1
	assert sync(path, [dir], false)!.cues == 0
	// But only its time says that it changed.
	update_settings(path, [SetArg{'comment_labels', 'CUT'}])!
	assert sync(path, [dir], false)!.cues == 0
	// Or its audio file is read again.
	audio := os.join_path(dir, 'asot-1.mp3')
	audio_stat := os.stat(audio)!
	os.utime(audio, int(audio_stat.atime), int(audio_stat.mtime + 10))!
	assert sync(path, [dir], false)!.cues == 1
	// Or it's forced.
	assert sync(path, [dir], true)!.cues == 1
	assert sync(path, [dir], false)!.cues == 0
}

fn test_sync_dry_run_and_remove() {
	dir := audio_files('remove', test_files)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	os.write_file(os.join_path(dir, 'asot-1.cue'), 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "One"\n    INDEX 01 00:00:00\n')!
	init_db(path)!

	// A dry run says what it would do, and does nothing.
	dry := sync_with(path, [dir], SyncOptions{ dry_run: true })!
	assert dry.added == 4 && dry.cues == 1 && dry.tracks == 1
	assert first_column(path, 'SELECT COUNT(*) FROM mixes')! == ['0']
	assert first_column(path, 'SELECT COUNT(*) FROM tracks')! == ['0']
	sync(path, [dir], false)!
	one := os.join_path(dir, 'asot-1.mp3')
	id := first_column(path, 'SELECT mix_id FROM mixes WHERE mix_path = ${sql_text(one)}')![0]
	set_mixes(path, [id], [SetArg{'listened', 'true'}])!
	mut db := open_db(path)!
	db.query("INSERT INTO mix_urls (mix_id, url) VALUES ('${id}', 'https://example.com')")!
	db.close()

	// Only what is gone is removed, and only with -remove.
	os.rm(one)!
	assert sync(path, [dir], false)!.removed == 0
	assert first_column(path, 'SELECT COUNT(*) FROM mixes')! == ['4']
	// Nor what isn't in the paths of the sync.
	other := os.join_path(dir, 'other.mp3')
	assert sync_with(path, [other], SyncOptions{ remove: true })!.removed == 0
	assert sync_with(path, [dir], SyncOptions{ remove: true, dry_run: true })!.removed == 1
	assert first_column(path, 'SELECT COUNT(*) FROM mixes')! == ['4']
	assert sync_with(path, [dir], SyncOptions{ remove: true })!.removed == 1
	assert first_column(path, 'SELECT COUNT(*) FROM mixes')! == ['3']
	// With its tracklist, its listens and its addresses.
	for table in ['tracklists_data', 'listened', 'mix_urls'] {
		assert first_column(path, 'SELECT COUNT(*) FROM ${table}')! == ['0'], table
	}
	// But not its track.
	assert first_column(path, 'SELECT track_tracklist_count FROM tracks')! == ['0']

	assert command_args(['turnip', 'sync', 'x', '-remove', '-dry-run']) == ['turnip', 'sync', '--remove',
		'--dry-run', 'x']
}

fn test_remove_kind() {
	dir := audio_files('remove_kind', test_files)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	cue := os.join_path(dir, 'asot-1.cue')
	os.write_file(cue, 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    PERFORMER "A"\n    TITLE "One"\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    PERFORMER "B"\n    TITLE "Two"\n    INDEX 01 00:00:01\n  TRACK 03 AUDIO\n    PERFORMER "C"\n    TITLE "Three"\n    INDEX 01 00:00:02\n')!
	init_db(path)!
	sync(path, [dir], false)!
	tracklist := fn [path] () []string {
		return first_column(path, 'SELECT track_title || CAST(tracklist_loved AS VARCHAR(5)) FROM tracklists ORDER BY tracklist_track_number') or {
			panic(err)
		}
	}
	keys := first_column(path, 'SELECT tracklist_id FROM tracklists ORDER BY tracklist_track_number')!
	set_kind(path, tracklists_kind, [keys[2]], [SetArg{'loved', 'true'}])!

	// A track of a tracklist is removed from its cue sheet, and the tracks after
	// it stay loved.
	assert remove_kind(path, tracklists_kind, [keys[1]], false)! == 1
	assert tracklist() == ['OneFALSE', 'ThreeTRUE']
	assert !os.read_file(cue)!.contains('Two')
	sync(path, [dir], true)!
	assert tracklist() == ['OneFALSE', 'ThreeTRUE']

	// What a mix or a track has can't be removed, and nothing is.
	if _ := remove_kind(path, artists_kind, ['A', 'B'], false) {
		assert false
	} else {
		assert err.msg() == 'artist "A" can not be removed, as it has 1 track (a sync would add it again), so nothing was removed'
	}
	if _ := remove_kind(path, genres_kind, [''], false) {
		assert false
	}
	if _ := remove_kind(path, tracks_kind, first_column(path, "SELECT track_id FROM tracks WHERE track_title = 'One'")!,
		false) {
		assert false
	}
	// What nothing has is removed, with its addresses.
	two := first_column(path, "SELECT track_id FROM tracks WHERE track_title = 'Two'")!
	assert remove_kind(path, tracks_kind, two, false)! == 1
	assert first_column(path, "SELECT COUNT(*) FROM tracks WHERE track_title = 'Two'")! == ['0']
	mut db := open_db(path)!
	db.query("INSERT INTO artist_urls (artist, url) VALUES ('b', 'https://example.com')")!
	db.close()
	assert remove_kind(path, artists_kind, ['B', 'Nobody'], false)! == 1
	assert first_column(path, 'SELECT COUNT(*) FROM artist_urls')! == ['0']
	assert first_column(path, "SELECT artist_name FROM artists WHERE artist_name = 'B'")! == []

	// A mix is removed from the database, and not its file.
	ids := first_column(path, 'SELECT mix_id FROM mixes')!
	assert remove_kind(path, mixes_kind, ids, false)! == 4
	assert first_column(path, 'SELECT COUNT(*) FROM mixes')! == ['0']
	assert os.exists(os.join_path(dir, 'asot-1.mp3'))

	// The edit page removes them by running the same command.
	assert remove_command('x.turnip', artists_kind, EditTarget{ query: 'WHERE artist_mix_count = 0' }) == [
		'artists',
		'--db',
		'x.turnip',
		'WHERE artist_mix_count = 0',
		'-remove',
	]
}

fn test_changed_columns() {
	columns := ['mix_title', 'n']
	query := 'SELECT mix_title, COUNT(*) AS n FROM mixes GROUP BY mix_title'
	// A column is added at the end, and removed by the name of its result.
	assert changed_columns(mixes_kind, query, columns, ColumnChange{ add: 'mix_artist' })? == 'SELECT mix_title, COUNT(*) AS n, mix_artist FROM mixes GROUP BY mix_title'
	assert changed_columns(mixes_kind, query, columns, ColumnChange{ remove: 'n' })? == 'SELECT mix_title FROM mixes GROUP BY mix_title'
	// What is already there isn't added, and the last isn't removed.
	assert changed_columns(mixes_kind, query, columns, ColumnChange{ add: 'mix_title' }) == none
	assert changed_columns(mixes_kind, 'SELECT mix_title FROM mixes', ['mix_title'], ColumnChange{ remove: 'mix_title' }) == none
	// What follows the FROM (or nothing) is the usual fields, as a SELECT.
	usual := changed_columns(tracks_kind, 'WHERE track_loved', tracks_kind.app_fields, ColumnChange{ remove: 'track_urls' })?
	assert usual == 'SELECT ${tracks_kind.app_fields.filter(it != 'track_urls').join(', ')}\nFROM tracks\nWHERE track_loved\nORDER BY ${tracks_kind.order}'
	mut with_added := genres_kind.app_fields.clone()
	with_added << 'genre_added_time'
	assert changed_columns(genres_kind, '', genres_kind.app_fields, ColumnChange{ add: 'genre_added_time' })? == genres_kind.select_from(with_added,
		'')
	// * is each of the columns, and DISTINCT stays.
	assert changed_columns(labels_kind, 'select * from labels where label_loved', [
		'label_name',
		'label_loved',
	], ColumnChange{ remove: 'label_loved' })? == 'select label_name from labels where label_loved'
	assert changed_columns(mixes_kind, 'SELECT DISTINCT mix_genre, mix_grouping FROM mixes', [
		'mix_genre',
		'mix_grouping',
	], ColumnChange{ remove: 'mix_genre' })? == 'SELECT DISTINCT mix_grouping FROM mixes'
	// A column is moved after another, or to the start.
	three := 'SELECT mix_title, mix_artist, mix_genre FROM mixes'
	names := ['mix_title', 'mix_artist', 'mix_genre']
	assert changed_columns(mixes_kind, three, names, ColumnChange{ move: 'mix_title', after: 'mix_genre' })? == 'SELECT mix_artist, mix_genre, mix_title FROM mixes'
	assert changed_columns(mixes_kind, three, names, ColumnChange{ move: 'mix_genre', after: 'mix_title' })? == 'SELECT mix_title, mix_genre, mix_artist FROM mixes'
	assert changed_columns(mixes_kind, three, names, ColumnChange{ move: 'mix_genre' })? == 'SELECT mix_genre, mix_title, mix_artist FROM mixes'
	// Where it is already is nothing.
	assert changed_columns(mixes_kind, three, names, ColumnChange{ move: 'mix_artist', after: 'mix_title' }) == none
	assert changed_columns(mixes_kind, three, names, ColumnChange{ move: 'mix_title' }) == none

	// The order is of a column, instead of the one it has (or the usual one),
	// and before a LIMIT.
	assert sorted_query(mixes_kind, three + ' ORDER BY mix_title LIMIT 3', 'mix_genre', true) == three + ' ORDER BY mix_genre DESC LIMIT 3'
	assert sorted_query(mixes_kind, three + ' LIMIT 3', 'mix_genre', false) == three + '\nORDER BY mix_genre LIMIT 3'
	assert sorted_query(mixes_kind, three, 'mix_genre', false) == three + '\nORDER BY mix_genre'
	assert sorted_query(tracks_kind, 'WHERE track_loved', 'track_title', false) == 'SELECT ${tracks_kind.app_fields.join(', ')}\nFROM tracks\nWHERE track_loved\nORDER BY track_title'

	// Commas in a function or a string aren't between columns.
	assert split_items(" a, COALESCE(b, 'x, y') AS c ,d ") == ['a', "COALESCE(b, 'x, y') AS c",
		'd']
	// What isn't a SELECT, or doesn't have a column for each of the result,
	// can't be changed.
	assert changed_columns(mixes_kind, 'WITH x AS (SELECT 1) SELECT * FROM x', ['n'], ColumnChange{ add: 'mix_title' }) == none
	assert changed_columns(mixes_kind, 'SELECT mix_title, mix_artist FROM mixes', ['mix_title'], ColumnChange{ add: 'mix_genre' }) == none

	// The app ticks the fields that the query has and adds the others, and
	// each column can be removed.
	path := library_db('columns')!
	defer {
		remove_db(path)
	}
	views := find_views(path)!
	mixes := views.filter(it.kind == 'mixes')[0]
	page := App{
		db_path: path
	}.view_page(Tabs{ views: views }, mixes, 'SELECT mix_title, mix_artist FROM mixes')
	assert page.contains('<td class="in"><span title="In the query">✓</span></td><td><code>mix_title</code>')
	added := query_address(mixes.path(), 'SELECT mix_title, mix_artist, mix_album FROM mixes')
	assert page.contains('<td class="in"><a class="add" href="${esc(added)}" title="Add mix_album to the query">+</a></td><td><code>mix_album</code>')
	removed := query_address(mixes.path(), 'SELECT mix_title FROM mixes')
	// Each column has a menu that changes the query.
	assert page.contains('<th>mix_artist <details class="menu column"><summary title="Change the column">▾</summary><div><a class="item" href="${esc(removed)}">Remove</a>')
	sorted := query_address(mixes.path(), 'SELECT mix_title, mix_artist FROM mixes\nORDER BY mix_artist DESC')
	assert page.contains('<a class="item" href="${esc(sorted)}">Sort descending</a>')
	moved := query_address(mixes.path(), 'SELECT mix_artist, mix_title FROM mixes')
	// The first column only moves right, and the last only left.
	assert page.contains('<a class="item" href="${esc(moved)}">Move left</a>')
	assert page.contains('<a class="item" href="${esc(moved)}">Move right</a>')
	assert page.count('>Move left</a>') == 1 && page.count('>Move right</a>') == 1
	assert !page.contains('Move after')
	// Text lists what is empty or isn't.
	empty := query_address(mixes.path(), "WHERE mix_artist = ''")
	assert page.contains('<a class="item" href="${esc(empty)}">Is empty</a>')
	not_empty := query_address(mixes.path(), "WHERE mix_artist <> ''")
	assert page.contains('<a class="item" href="${esc(not_empty)}">Is not empty</a>')
	numbers := App{
		db_path: path
	}.view_page(Tabs{ views: views }, mixes, 'SELECT mix_title, mix_duration FROM mixes')
	assert numbers.count('>Is empty</a>') == 1
}

fn test_no_nulls() {
	path := library_db('no_nulls')!
	defer {
		remove_db(path)
	}
	mut db := open_db(path)!
	// A row that is added without them has the defaults, which aren't NULL.
	db.query("INSERT INTO mixes_data (path) VALUES ('/new.mp3')")!
	db.query("INSERT INTO tracks_data (id) VALUES ('39999999')")!
	for table, of in url_tables {
		db.query("INSERT INTO ${table} (${quoted_name(of)}, url) VALUES ('x', 'https://new.example')")!
	}
	// No column can be NULL.
	not_null := {
		'mixes_data':      ['id', 'name', 'title', 'grouping', 'track_number', 'duration', 'cue_path',
			'loved', 'tracklist']
		'tracks_data':     ['artist', 'title', 'version', 'loved']
		'tracklists_data': ['duration', 'notes', 'label', 'estimated', 'loved']
		'artists_data':    ['notes', 'loved']
		'genres_data':     ['loved']
		'labels_data':     ['notes', 'loved']
		'groupings_data':  ['notes', 'cover_id', 'loved']
		'mix_urls':        ['notes']
		'label_urls':      ['notes']
		'fields':          ['cli_name', 'id3_tag']
	}
	for table, columns in not_null {
		for column in columns {
			db.query('UPDATE ${table} SET ${quoted_name(column)} = NULL') or { continue }
			assert false, '${table}.${column} can be NULL'
		}
	}
	db.close()
	assert row_of(path, "SELECT mix_title, mix_name, mix_display_name, mix_track_number, mix_loved, mix_cue_path, mix_track_count FROM mixes WHERE mix_path = '/new.mp3'")! == [
		'',
		'',
		'/new.mp3',
		'0',
		'false',
		'',
		'0',
	]
	assert row_of(path, "SELECT track_artist, track_labels, track_urls FROM tracks WHERE track_id = '39999999'")! == [
		'',
		'',
		'',
	]
	// The mixes without a grouping are = ''.
	assert first_column(path, "SELECT mix_id FROM mixes WHERE mix_grouping = '' ORDER BY mix_id")!.len > 0
}

fn row_of(path string, query string) ![]string {
	return run_query(path, query)!.rows[0].map(it.text)
}

fn test_set_related() {
	path := library_db('set_related')!
	defer {
		remove_db(path)
	}
	assert set_lines('b\n\n a \nB\nb', false) == ['b', 'a', 'B']
	assert set_lines('b\n\n a \nB\nb', true) == ['b', 'a']

	row := fn [path] (query string) ![]string {
		return run_query(path, query)!.rows[0].map(it.text)
	}
	// The addresses are one per line, which are all it has after. Those of an
	// artist are only in the database (see test_set_cue_fields for a mix and a
	// track).
	set_kind(path, artists_kind, ['Sound Quelle'], [SetArg{'urls', 'https://artist.example'}])!
	assert row("SELECT artist_urls FROM artists WHERE artist_name = 'Sound Quelle'")! == [
		'https://artist.example',
	]
	set_kind(path, artists_kind, ['Sound Quelle'], [SetArg{'urls', ''}])!
	assert row("SELECT artist_url_count FROM artists WHERE artist_name = 'Sound Quelle'")! == ['0']

	set_kind(path, groupings_kind, ['Colorcast'], [SetArg{'urls', 'https://b.example\nhttps://a.example\nhttps://b.example'}])!
	assert row("SELECT grouping_urls FROM groupings WHERE grouping_name = 'Colorcast'")! == [
		'https://a.example\nhttps://b.example',
	]
	if _ := set_kind(path, tracklists_kind, ['x'], [SetArg{'urls', 'https://x.example'}]) {
		assert false
	}

	// The edit page has them one per line.
	app := App{
		db_path: path
	}
	tabs := Tabs{
		views: find_views(path)!
	}
	page := app.edit_page(tabs, tracks_kind, EditTarget{ key: '31111111' }, '', map[string]string{},
		'').body
	assert page.contains('<textarea name="labels" rows="3" placeholder="One label per line"')
	assert page.contains('<textarea name="urls" rows="3" placeholder="One address per line"')
}

fn test_set_cue_fields() {
	dir := audio_files('track_labels', ['asot-1.mp3', 'other.mp3'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	init_db(path)!
	// The same track is in two cue sheets, with another track in one of them.
	os.write_file(os.join_path(dir, 'asot-1.cue'), 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "Same [Old]"\n    PERFORMER "X"\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    TITLE "Other [Keep]"\n    PERFORMER "Y"\n    INDEX 01 00:01:00\n')!
	os.write_file(os.join_path(dir, 'other.cue'), 'FILE "other.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "Same"\n    PERFORMER "X"\n    INDEX 01 00:00:00\n')!
	sync(path, [dir], false)!
	id := first_column(path, "SELECT track_id FROM tracks WHERE track_title = 'Same'")![0]

	// Each cue sheet that has the track has its labels, which are read back.
	// A label is without its case, and a new one is a label.
	set_kind(path, tracks_kind, [id], [SetArg{'labels', 'Armada\nArmind\narmada'}])!
	for name in ['asot-1.cue', 'other.cue'] {
		cue := os.read_file(os.join_path(dir, name))!
		// A REM LABEL for each, and together in the title.
		assert cue.contains('TITLE "Same [Armada / Armind]"\n    REM LABEL "Armada"\n    REM LABEL "Armind"\n'), name
	}
	assert first_column(path, "SELECT label_track_count FROM labels WHERE label_name = 'Armind'")! == [
		'1',
	]
	// The other track of a cue sheet is as it was.
	assert os.read_file(os.join_path(dir, 'asot-1.cue'))!.contains('REM LABEL "Keep"')
	assert first_column(path, 'SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}')! == [
		'Armada / Armind',
	]

	// What is removed is removed from the cue sheets, so a sync doesn't add it
	// back.
	set_kind(path, tracks_kind, [id], [SetArg{'labels', 'Armind'}])!
	assert !os.read_file(os.join_path(dir, 'other.cue'))!.contains('Armada')
	sync_with(path, [dir], SyncOptions{
		force: true
		quiet: true
	})!
	assert first_column(path, 'SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}')! == [
		'Armind',
	]
	// No labels at all.
	set_kind(path, tracks_kind, [id], [SetArg{'labels', ''}])!
	assert !os.read_file(os.join_path(dir, 'other.cue'))!.contains('REM LABEL')
	assert first_column(path, 'SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}')! == [
		'',
	]

	// The addresses of a track are a REM URL each, in the cue sheets of its
	// mixes.
	urls := fn [path] (query string) string {
		return first_column(path, query) or { panic(err) }[0]
	}
	set_kind(path, tracks_kind, [id], [SetArg{'urls', 'https://t2.example\nhttps://t1.example'}])!
	assert os.read_file(os.join_path(dir, 'other.cue'))!.contains('    REM URL "https://t2.example"\n    REM URL "https://t1.example"\n    PERFORMER "X"')
	assert urls('SELECT track_urls FROM tracks WHERE track_id = ${sql_text(id)}') == 'https://t1.example\nhttps://t2.example'
	set_kind(path, tracks_kind, [id], [SetArg{'urls', 'https://t1.example'}])!
	assert !os.read_file(os.join_path(dir, 'asot-1.cue'))!.contains('t2.example')
	assert urls('SELECT track_urls FROM tracks WHERE track_id = ${sql_text(id)}') == 'https://t1.example'

	// The addresses of a mix are before its tracks, in place of the ones that
	// it had.
	mix_id := urls("SELECT mix_id FROM mixes WHERE mix_path LIKE '%other.mp3'")
	set_kind(path, mixes_kind, [mix_id], [SetArg{'urls', 'https://m.example'}])!
	other := os.read_file(os.join_path(dir, 'other.cue'))!
	assert other.contains('\nREM URL "https://m.example"\n') && other.index('REM URL "https://m.example"')? < other.index('FILE ')?
	set_kind(path, mixes_kind, [mix_id], [SetArg{'urls', 'https://m2.example'}])!
	assert !os.read_file(os.join_path(dir, 'other.cue'))!.contains('m.example"')
	assert urls('SELECT mix_urls FROM mixes WHERE mix_id = ${sql_text(mix_id)}') == 'https://m2.example'
	// Setting its tracklist keeps the addresses of the mix and of its tracks.
	set_kind(path, mixes_kind, [mix_id], [SetArg{'tracklist', 'X - Same\nZ - New'}])!
	other2 := os.read_file(os.join_path(dir, 'other.cue'))!
	assert other2.contains('REM URL "https://m2.example"') && other2.contains('REM URL "https://t1.example"')

	// A cue sheet that would be the same isn't written again.
	unchanged := os.read_file(os.join_path(dir, 'other.cue'))!
	set_kind(path, mixes_kind, [mix_id], [SetArg{'urls', 'https://m2.example'}])!
	assert os.read_file(os.join_path(dir, 'other.cue'))! == unchanged

	// Setting a tracklist keeps the labels of a track that has none in it,
	// and a label that it has is the labels of the track, which the other cue
	// sheets of the track have too.
	set_kind(path, tracks_kind, [id], [SetArg{'labels', 'Kept'}])!
	asot_id := urls("SELECT mix_id FROM mixes WHERE mix_path LIKE '%asot-1.mp3'")
	set_kind(path, mixes_kind, [asot_id], [SetArg{'tracklist', 'X - Same\nY - Other'}])!
	assert os.read_file(os.join_path(dir, 'asot-1.cue'))!.contains('TITLE "Same [Kept]"')
	set_kind(path, mixes_kind, [asot_id], [SetArg{'tracklist', 'X - Same [New / Kept]\nY - Other'}])!
	assert urls('SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}') == 'Kept / New'
	assert os.read_file(os.join_path(dir, 'other.cue'))!.contains('TITLE "Same [Kept / New]"\n    REM LABEL "Kept"\n    REM LABEL "New"\n')

	// A label that is given another name is that in every cue sheet of its
	// tracks.
	set_kind(path, labels_kind, ['New'], [SetArg{'name', 'Renamed'}])!
	for name in ['asot-1.cue', 'other.cue'] {
		cue := os.read_file(os.join_path(dir, name))!
		assert cue.contains('REM LABEL "Renamed"') && !cue.contains('REM LABEL "New"'), name
	}
	assert urls('SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}') == 'Kept / Renamed'
	assert first_column(path, "SELECT label_name FROM labels WHERE label_name IN ('New', 'Renamed')")! == [
		'Renamed',
	]

	// A cue sheet that turnip wrote is all that they have, such as one that is
	// changed by hand without a label.
	asot_cue := os.join_path(dir, 'asot-1.cue')
	os.write_file(asot_cue, os.read_file(asot_cue)!.replace('    REM LABEL "Kept"\n', '').replace('[Kept / Renamed]',
		'[Renamed]'))!
	sync_with(path, [asot_cue], SyncOptions{
		force: true
		quiet: true
	})!
	assert urls('SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}') == 'Renamed'

	// A cue sheet that is written by something else, with the same number of
	// tracks, takes nothing from the database.
	os.write_file(os.join_path(dir, 'other.cue'), 'FILE "other.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "Same"\n    PERFORMER "X"\n    REM LABEL "Ext1"\n    REM LABEL "Ext2"\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    TITLE "New"\n    PERFORMER "Z"\n    INDEX 01 00:01:00\n')!
	sync_with(path, [dir], SyncOptions{
		force: true
		quiet: true
	})!
	assert urls('SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}') == 'Renamed'
	assert urls('SELECT track_urls FROM tracks WHERE track_id = ${sql_text(id)}') == 'https://t1.example'
	assert urls('SELECT mix_urls FROM mixes WHERE mix_id = ${sql_text(mix_id)}') == 'https://m2.example'

	// With another number of tracks it's a new tracklist, so the mix and its
	// tracks have only what it has.
	os.write_file(os.join_path(dir, 'other.cue'), 'REM URL "https://sheet.example"\nFILE "other.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "Same"\n    PERFORMER "X"\n    REM URL "https://t3.example"\n    INDEX 01 00:00:00\n')!
	sync_with(path, [dir], SyncOptions{
		force: true
		quiet: true
	})!
	assert urls('SELECT mix_urls FROM mixes WHERE mix_id = ${sql_text(mix_id)}') == 'https://sheet.example'
	assert urls('SELECT track_urls FROM tracks WHERE track_id = ${sql_text(id)}') == 'https://t3.example'
	assert urls('SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}') == ''

	// A label that is removed is taken away from its tracks, in their cue
	// sheets (and their titles) too, and then it's removed.
	set_kind(path, tracks_kind, [id], [SetArg{'labels', 'Gone\nStay'}])!
	assert os.read_file(os.join_path(dir, 'other.cue'))!.contains('TITLE "Same [Gone / Stay]"')
	if _ := remove_kind(path, labels_kind, ['Gone'], false) {
		assert false
	}
	assert os.read_file(os.join_path(dir, 'other.cue'))!.contains('Gone')
	assert remove_kind(path, labels_kind, ['Gone'], true)! == 1
	for name in ['asot-1.cue', 'other.cue'] {
		cue := os.read_file(os.join_path(dir, name))!
		assert cue.contains('TITLE "Same [Stay]"\n    REM LABEL "Stay"\n') && !cue.contains('Gone'), name
	}
	assert urls('SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}') == 'Stay'
	assert first_column(path, "SELECT label_name FROM labels WHERE label_name = 'Gone'")! == []
}

// decodes is if all of the audio of a file can be decoded, without errors.
fn decodes(path string) bool {
	result := os.execute('ffmpeg -v error -i ${os.quoted_path(path)} -f null -')
	return result.exit_code == 0 && result.output.trim_space() == ''
}

// m4a_tags are the tags of an MP4 file as ffprobe reads them.
fn m4a_tags(path string) map[string]string {
	result := os.execute('ffprobe -v error -show_entries format_tags -of default=noprint_wrappers=1 ${os.quoted_path(path)}')
	mut tags := map[string]string{}
	for line in result.output.split_into_lines() {
		if line.starts_with('TAG:') {
			tags[line[4..].all_before('=')] = line.all_after('=')
		}
	}
	return tags
}

fn test_set_m4a() {
	dir := audio_files('set_m4a', ['guest-1.m4a'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	m4a := os.join_path(dir, 'guest-1.m4a')
	init_db(path)!
	sync(path, [dir], false)!
	assert row_of(path, 'SELECT mix_title, mix_artist, mix_grouping, mix_genre, mix_date, mix_track_number, mix_track_total FROM mixes')! == [
		'Guest Mix 1',
		'Someone',
		'Guest Mixes',
		'House',
		'2025',
		'3',
		'9',
	]
	id := first_column(path, 'SELECT mix_id FROM mixes')![0]
	png := os.join_path(dir, 'art.png')
	assert os.execute('ffmpeg -v error -f lavfi -i color=red:s=40x30 -frames:v 1 ${os.quoted_path(png)}').exit_code == 0

	// The moov of this file is after the audio, so it's written in place.
	set_mixes(path, [id], [SetArg{'title', 'A Much Longer Title Than It Was'},
		SetArg{'grouping', 'Other'}, SetArg{'date', '2025-06-01'}, SetArg{'track_total', '12'},
		SetArg{'comment', 'Nice'}, SetArg{'cover', png}, SetArg{'genre', ''}])!
	tags := m4a_tags(m4a)
	assert tags['title'] == 'A Much Longer Title Than It Was'
	assert tags['grouping'] == 'Other'
	assert tags['date'] == '2025-06-01'
	assert tags['track'] == '3/12'
	assert tags['comment'] == 'Nice'
	assert 'genre' !in tags
	// What turnip doesn't know is kept.
	assert tags['copyright'] == 'Kept'
	assert decodes(m4a)
	assert tag_picture(m4a)? == os.read_bytes(png)!
	assert cover_art_size(m4a) == int(os.file_size(png))
	assert row_of(path, 'SELECT mix_title, mix_cover_format, mix_cover_width, mix_cover_height FROM mixes')! == [
		'A Much Longer Title Than It Was',
		'png',
		'40',
		'30',
	]

	// A total needs a number, and a number is a number. Nothing is changed.
	before := os.read_bytes(m4a)!
	if _ := set_mixes(path, [id], [SetArg{'track_number', ''}]) {
		assert false
	} else {
		assert err.msg().contains('a track total needs a track number')
	}
	if _ := set_mixes(path, [id], [SetArg{'disc_number', 'two'}]) {
		assert false
	} else {
		assert err.msg().contains('"two" is not a number for disc_number')
	}
	assert os.read_bytes(m4a)! == before

	// With moov before the audio (as most M4A files are), moov that is larger
	// moves the audio, and the chunk offsets with it. Then there is padding
	// for the next time.
	fast := os.join_path(dir, 'fast.m4a')
	assert os.execute('ffmpeg -v error -i ${os.quoted_path(m4a)} -map 0:a -c copy -movflags +faststart ${os.quoted_path(fast)}').exit_code == 0
	top := mp4_top_boxes(fast)!.map(it.typ)
	assert top.index('moov') < top.index('mdat')
	mp4_write_fields(fast, [SetArg{'artist', 'Somebody With A Longer Name'}])!
	assert m4a_tags(fast)['artist'] == 'Somebody With A Longer Name'
	assert decodes(fast)
	size := os.file_size(fast)
	mp4_write_fields(fast, [SetArg{'album', 'An Album'}, SetArg{'disc_number', '1/2'}])!
	assert os.file_size(fast) == size
	assert m4a_tags(fast)['album'] == 'An Album'
	assert m4a_tags(fast)['disc'] == '1/2'
	assert m4a_tags(fast)['artist'] == 'Somebody With A Longer Name'
	assert decodes(fast)
	// Smaller in place too.
	mp4_write_fields(fast, [SetArg{'album', ''}, SetArg{'artist', 'S'}])!
	assert os.file_size(fast) == size
	assert m4a_tags(fast)['artist'] == 'S'
	assert decodes(fast)
}

fn test_set_cover() {
	dir := audio_files('set_cover', ['asot-1.mp3'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	init_db(path)!
	sync(path, [dir], false)!
	id := first_column(path, 'SELECT mix_id FROM mixes')![0]
	cover_of := fn [path] () []string {
		return row_of(path, 'SELECT mix_cover, mix_cover_format, mix_cover_size FROM mixes') or {
			panic(err)
		}
	}
	assert cover_of() == ['', '', '0']
	jpeg := os.join_path(dir, 'art.jpg')
	png := os.join_path(dir, 'art.png')
	for image in [jpeg, png] {
		assert os.execute('ffmpeg -v error -f lavfi -i color=blue:s=80x60 -frames:v 1 ${os.quoted_path(image)}').exit_code == 0
	}

	// It's written to the file as it is, and read back.
	set_mixes(path, [id], [SetArg{'cover', jpeg}])!
	jpeg_cover := cover_of()
	assert jpeg_cover[0] != '' && jpeg_cover[1..] == ['jpeg', os.file_size(jpeg).str()]
	assert row_of(path, 'SELECT mix_cover_width, mix_cover_height FROM mixes')! == [
		'80',
		'60',
	]
	set_mixes(path, [id], [SetArg{'cover', png}])!
	assert cover_of()[1..] == ['png', os.file_size(png).str()]
	// It's the only picture of the file.
	frames := id3_read_tag(os.join_path(dir, 'asot-1.mp3'))!.frames.filter(it.id == 'APIC')
	assert frames.len == 1
	// It's read from the tag as ffmpeg would read it, without ffmpeg.
	mp3 := os.join_path(dir, 'asot-1.mp3')
	assert id3_picture(mp3)? == os.read_bytes(png)!
	assert cover_art_size(mp3) == int(os.file_size(png))
	assert cover_input(mp3)! != mp3
	assert id3_picture(png) == none

	// Empty removes it.
	set_mixes(path, [id], [SetArg{'cover', ''}])!
	assert cover_of() == ['', '', '0']

	// What isn't an image, can't be read or can't be downloaded is an error,
	// and nothing is changed.
	os.write_file(os.join_path(dir, 'notes.txt'), 'notes')!
	for wrong in [os.join_path(dir, 'notes.txt'), os.join_path(dir, 'none.jpg'),
		'http://127.0.0.1:1/art.jpg'] {
		if _ := set_mixes(path, [id], [SetArg{'cover', wrong}]) {
			assert false, wrong
		} else {
			assert err.msg().contains(wrong), err.msg()
		}
	}
	assert cover_of() == ['', '', '0']
}

fn test_cover_files() {
	dir := audio_files('cover_files', ['asot-1.mp3', 'other.mp3'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	// A mix with cover art in a folder of its own, and one without.
	os.mkdir_all(os.join_path(dir, 'a'))!
	jpeg := os.join_path(dir, 'art.jpg')
	assert os.execute('ffmpeg -v error -f lavfi -i color=red:s=64x64 -frames:v 1 ${os.quoted_path(jpeg)}').exit_code == 0
	with_art := os.join_path(dir, 'a', 'one.mp3')
	assert os.execute('ffmpeg -v error -i ${os.quoted_path(os.join_path(dir, 'asot-1.mp3'))} -i ${os.quoted_path(jpeg)} -map 0:a -map 1 -c copy -id3v2_version 3 -disposition:v attached_pic ${os.quoted_path(with_art)}').exit_code == 0
	os.rm(os.join_path(dir, 'asot-1.mp3'))!
	os.rm(jpeg)!
	path := os.join_path(dir, 'db.turnip')
	init_db(path)!

	// It's not written by default.
	sync(path, [dir], false)!
	cover := os.join_path(dir, 'a', 'cover.jpg')
	assert !os.exists(cover)
	assert find_settings(path)!.filter(it.name == 'cover_file')[0].value == 'false'

	// It is when it's set, as it is in the file, and not where there is no cover
	// art.
	update_settings(path, [SetArg{'cover_file', 'true'}])!
	sync_with(path, [dir], SyncOptions{
		force: true
		quiet: true
	})!
	assert os.exists(cover) && os.read_bytes(cover)!.len > 0
	assert os.read_bytes(cover)![..2] == [u8(0xff), 0xd8]
	assert !os.exists(os.join_path(dir, 'cover.jpg'))

	// One that is there is replaced when it's not the cover art of the first
	// mix of the folder (such as one that was moved there with another mix),
	// and is left as it is when it is.
	written := os.read_bytes(cover)!
	os.write_file(cover, 'another mix')!
	sync_with(path, [dir], SyncOptions{
		force: true
		quiet: true
	})!
	assert os.read_bytes(cover)! == written
	time.sleep(1100 * time.millisecond)
	before := os.file_last_mod_unix(cover)
	sync_with(path, [dir], SyncOptions{
		force: true
		quiet: true
	})!
	assert os.file_last_mod_unix(cover) == before
	if _ := update_settings(path, [SetArg{'cover_file', 'maybe'}]) {
		assert false
	}
}

fn test_label_rules() {
	rules := LabelRules{
		ignored:  {
			'free': true
		}
		comments: [default_comment_labels]
	}
	l1, c1, m1 := rules.split('A / #12', 'C')
	assert l1 == 'A' && c1 == 'C, #12' && m1
	l2, c2, m2 := rules.split('#12', '')
	assert l2 == '' && c2 == '#12' && m2
	l3, c3, m3 := rules.split('A / B', 'C')
	assert l3 == 'A / B' && c3 == 'C' && !m3
	// The whole of it has to match.
	assert !rules.is_comment('#12b') && !rules.is_comment('X #12')
	assert !rules.is_label('FREE') && !rules.is_label('#7') && rules.is_label('Armada')
	// Comments are matched without their case.
	cased := LabelRules{
		comments: ['ep \\d+']
	}
	assert cased.is_comment('EP 12') && cased.is_comment('Ep 3') && !cased.is_comment('EPX 3')

	dir := audio_files('label_rules', ['asot-1.mp3'])!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'db.turnip')
	init_db(path)!
	settings := find_settings(path)!
	assert settings.filter(it.name == 'comment_labels')[0].value == '#\\d+'
	assert settings.filter(it.name == 'ignore_labels')[0].value == ''
	update_settings(path, [SetArg{'ignore_labels', 'Free\nWhite'}])!
	if _ := update_settings(path, [SetArg{'comment_labels', '(unclosed'}]) {
		assert false
	}

	// A label that is ignored isn't a label of a track, and one that is a
	// comment is its comment, which the cue sheet is written with.
	cue := os.join_path(dir, 'asot-1.cue')
	os.write_file(cue, 'FILE "asot-1.mp3" MP3\n  TRACK 01 AUDIO\n    TITLE "Same [ARMADA / free / #12]"\n    PERFORMER "X"\n    INDEX 01 00:00:00\n')!
	sync(path, [dir], false)!
	assert first_column(path, "SELECT track_labels FROM tracks WHERE track_title = 'Same'")! == [
		'ARMADA',
	]
	assert first_column(path, "SELECT label_name FROM labels WHERE label_name IN ('free', '#12')")! == []
	assert first_column(path, "SELECT tracklist_notes FROM tracklists WHERE track_title = 'Same'")! == [
		'#12',
	]
	text := os.read_file(cue)!
	assert text.contains('TITLE "Same [ARMADA / free] {#12}"') && text.contains('REM COMMENT "#12"')
	assert !text.contains('REM LABEL "#12"')

	// Setting the labels of a track leaves them out too.
	id := first_column(path, "SELECT track_id FROM tracks WHERE track_title = 'Same'")![0]
	set_kind(path, tracks_kind, [id], [SetArg{'labels', 'White\nAnjuna\n#3'}])!
	assert first_column(path, 'SELECT track_labels FROM tracks WHERE track_id = ${sql_text(id)}')! == [
		'Anjuna',
	]
}

fn test_probe_json() {
	assert probe_json('{\n}\n') == '{\n}\n'
	assert probe_json('[mjpeg @ 0xa8] No JPEG data found in image\n{\n  "streams": []\n}\n') == '{\n  "streams": []\n}\n'
	assert probe_json('') == ''
}
