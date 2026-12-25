module main

import elliotchance.vsql.vsql

// views_table has the tabs of the app. A view is a kind of thing (such as
// "mixes") with the query that lists them, and tab_order is where its tab is. The one that is_main
// is the tab that the app opens with. The views only exist in the database.
const views_table = 'CREATE TABLE views (
	id VARCHAR NOT NULL,
	kind VARCHAR NOT NULL,
	name VARCHAR NOT NULL,
	query VARCHAR NOT NULL,
	tab_order INTEGER NOT NULL,
	is_main BOOLEAN NOT NULL,
	row_count INTEGER,
	PRIMARY KEY (id)
)'

// view_kinds are the kinds of thing that a view can be of, in the order of the
// views of a new database.
const view_kinds = kinds.map(it.name)

// main_kind is the view that is the main one in a new database.
const main_kind = 'mixes'

// View is a tab of the app.
struct View {
	id string
	// kind is one of view_kinds.
	kind string
	name string
	// query is the SQL that lists what the view has, which is always a whole
	// SELECT (see view_query_for).
	query   string
	order   int
	is_main bool
	// row_count is how many rows its query had when it was last run, as the
	// app shows it on its tab without running it. It's none when it never ran.
	row_count ?int
}

// path is where the view is in the app.
fn (v View) path() string {
	return '/views/${v.id}'
}

// add_default_views adds a view of everything for each kind to a new database.
fn add_default_views(mut db Db) ! {
	mut ids := map[string]bool{}
	for i, kind in kinds {
		insert_view(mut db, View{
			id:      new_id(view_id_prefix, mut ids)
			kind:    kind.name
			name:    kind.name.capitalize()
			query:   kind.app_query()
			order:   i + 1
			is_main: kind.name == main_kind
		})!
	}
}

fn insert_view(mut db Db, view View) ! {
	mut insert := db.prepare('INSERT INTO views (id, kind, name, query, tab_order, is_main) VALUES (?, ?, ?, ?, ?, ?)')!
	insert.query({
		'?1': vsql.new_varchar_value(view.id)
		'?2': vsql.new_varchar_value(view.kind)
		'?3': vsql.new_varchar_value(view.name)
		'?4': vsql.new_varchar_value(view.query)
		'?5': vsql.new_integer_value(view.order)
		'?6': vsql.new_boolean_value(view.is_main)
	})!
}

// read_views is the views in the order of their tabs.
fn read_views(mut db Db) ![]View {
	mut views := []View{}
	for row in db.query('SELECT id, kind, name, query, tab_order, is_main, row_count FROM views')! {
		row_count := row.get('ROW_COUNT')!
		views << View{
			id:        row.get_string('ID')!
			kind:      row.get_string('KIND')!
			name:      row.get_string('NAME')!
			query:     row.get_string('QUERY')!
			order:     int(row.get('TAB_ORDER')!.int_value())
			is_main:   is_loved(row.get('IS_MAIN')!)
			row_count: if row_count.is_null { none } else { int(row_count.int_value()) }
		}
	}
	views.sort(a.order < b.order)

	return views
}

// find_views is the views of a database in the order of their tabs.
fn find_views(db_path string) ![]View {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	return read_views(mut db)
}

// add_view adds a view as the last tab. Without a name it has the name of its
// kind, with a number if there is already a view with that name. Its query is
// for what it's given (see view_query_for), which has to run.
fn add_view(db_path string, kind_name string, name string, given string) !View {
	kind := kind_of(kind_name) or { return error('"${kind_name}" is not a type of tab') }
	query := view_query_for(db_path, kind, given)!
	result := run_query(db_path, query)!

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	views := read_views(mut db)!
	mut ids := map[string]bool{}
	for view in views {
		ids[view.id] = true
	}
	view := View{
		id:        new_id(view_id_prefix, mut ids)
		kind:      kind.name
		name:      if name.trim_space() == '' {
			new_view_name(views, kind.name.capitalize())
		} else {
			name.trim_space()
		}
		query:     query
		order:     if views.len == 0 { 1 } else { views.last().order + 1 }
		is_main:   views.len == 0
		row_count: result.rows.len
	}
	insert_view(mut db, view)!
	write_row_count(mut db, view.id, result.rows.len)!

	return view
}

// duplicate_view adds a copy of a view (its kind and its query) as the tab
// after it, which isn't the main one. Without a name it has the name of the
// view with a number (see new_view_name), such as "Mixes 2". The query can be
// set too (see view_query_for), which has to run.
fn duplicate_view(db_path string, id string, sets []SetArg) !View {
	check_view_sets(sets)!
	if _ := last_set(sets, 'main') {
		return error('a duplicate is not the main view, which is set after it is added')
	}
	from := find_view(db_path, id)!
	kind := kind_of(from.kind) or { return error('"${from.kind}" is not a type of tab') }
	mut query := from.query
	mut row_count := from.row_count
	if given := last_set(sets, 'query') {
		query = view_query_for(db_path, kind, given)!
		row_count = run_query(db_path, query)!.rows.len
	}
	name := (last_set(sets, 'name') or { '' }).trim_space()
	if name == '' {
		if _ := last_set(sets, 'name') {
			return error('a view has to have a name')
		}
	}

	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	views := read_views(mut db)!
	mut ids := map[string]bool{}
	for view in views {
		ids[view.id] = true
	}
	view := View{
		id:        new_id(view_id_prefix, mut ids)
		kind:      from.kind
		name:      if name == '' { new_view_name(views, from.name) } else { name }
		query:     query
		order:     from.order + 1
		row_count: row_count
	}
	db.query('START TRANSACTION')!
	mut shift := db.prepare('UPDATE views SET tab_order = tab_order + 1 WHERE tab_order > ?')!
	shift.query({
		'?1': vsql.new_integer_value(from.order)
	}) or {
		db.query('ROLLBACK')!
		return err
	}
	insert_view(mut db, view) or {
		db.query('ROLLBACK')!
		return err
	}
	if n := row_count {
		write_row_count(mut db, view.id, n) or {
			db.query('ROLLBACK')!
			return err
		}
	}
	db.query('COMMIT')!

	return view
}

// write_row_count keeps how many rows the query of a view has (see
// View.row_count).
fn write_row_count(mut db Db, id string, n int) ! {
	mut update := db.prepare('UPDATE views SET row_count = ? WHERE id = ?')!
	update.query({
		'?1': vsql.new_integer_value(n)
		'?2': vsql.new_varchar_value(id)
	})!
}

// save_view_result makes a query that was run the query of a view, with how
// many rows it had (see View.row_count), and is the view that it is then.
// Nothing is written if that's what it has already.
fn save_view_result(db_path string, view View, query string, n int) !View {
	saved := View{
		...view
		query:     query.trim_space()
		row_count: n
	}
	if kept := view.row_count {
		if kept == n && view.query == saved.query {
			return saved
		}
	}

	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut update := db.prepare('UPDATE views SET query = ?, row_count = ? WHERE id = ?')!
	update.query({
		'?1': vsql.new_varchar_value(saved.query)
		'?2': vsql.new_integer_value(n)
		'?3': vsql.new_varchar_value(view.id)
	})!

	return saved
}

// new_view_name is a name that no view has: the name, or else the name with the
// first number from 2 that makes it one.
fn new_view_name(views []View, name string) string {
	names := views.map(it.name.to_lower())
	if name.to_lower() !in names {
		return name
	}
	for n := 2; true; n++ {
		if '${name} ${n}'.to_lower() !in names {
			return '${name} ${n}'
		}
	}

	return name
}

// rename_view changes the name of a view.
fn rename_view(db_path string, id string, name string) ! {
	if name.trim_space() == '' {
		return error('a tab has to have a name')
	}

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	if !read_views(mut db)!.any(it.id == id) {
		return error('there is no tab ${id}')
	}
	mut update := db.prepare('UPDATE views SET name = ? WHERE id = ?')!
	update.query({
		'?1': vsql.new_varchar_value(name.trim_space())
		'?2': vsql.new_varchar_value(id)
	})!
}

// save_view_query changes the query of a view to the one for what is given
// (see view_query_for), which has to run.
fn save_view_query(db_path string, id string, given string) ! {
	view := find_view(db_path, id) or { return error('there is no tab ${id}') }
	kind := kind_of(view.kind) or { return error('"${view.kind}" is not a type') }
	query := view_query_for(db_path, kind, given)!
	result := run_query(db_path, query)!

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut update := db.prepare('UPDATE views SET query = ?, row_count = ? WHERE id = ?')!
	update.query({
		'?1': vsql.new_varchar_value(query)
		'?2': vsql.new_integer_value(result.rows.len)
		'?3': vsql.new_varchar_value(id)
	})!
}

// remove_view removes a view. The first of the others becomes the main one if
// it was, and the only view can't be removed, so there is always a main one.
fn remove_view(db_path string, id string) ! {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	views := read_views(mut db)!
	removed := views.filter(it.id == id)
	if removed.len == 0 {
		return error('there is no tab ${id}')
	}
	if views.len == 1 {
		return error('the only tab can not be removed')
	}

	mut delete := db.prepare('DELETE FROM views WHERE id = ?')!
	delete.query({
		'?1': vsql.new_varchar_value(id)
	})!
	if removed[0].is_main {
		write_main_view(mut db, views.filter(it.id != id)[0].id)!
	}
}

// set_main_view makes a view the one that the app opens with.
fn set_main_view(db_path string, id string) ! {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	if !read_views(mut db)!.any(it.id == id) {
		return error('there is no tab ${id}')
	}
	write_main_view(mut db, id)!
}

fn write_main_view(mut db Db, id string) ! {
	mut clear := db.prepare('UPDATE views SET is_main = ? WHERE is_main = ?')!
	clear.query({
		'?1': vsql.new_boolean_value(false)
		'?2': vsql.new_boolean_value(true)
	})!
	mut set := db.prepare('UPDATE views SET is_main = ? WHERE id = ?')!
	set.query({
		'?1': vsql.new_boolean_value(true)
		'?2': vsql.new_varchar_value(id)
	})!
}

// main_view is the view that the app opens with.
fn main_view(views []View) ?View {
	for view in views {
		if view.is_main {
			return view
		}
	}
	if views.len > 0 {
		return views[0]
	}

	return none
}

// target_view is the view that a link to a kind of thing goes to: the one of
// that kind that is named as the kind (such as "Mixes", without its case), or
// the first one of that kind if there isn't one.
fn target_view(views []View, kind string) ?View {
	of_kind := views.filter(it.kind == kind)
	for view in of_kind {
		if view.name.to_lower() == kind {
			return view
		}
	}
	if of_kind.len > 0 {
		return of_kind[0]
	}

	return none
}

// find_view is the view that has an ID.
fn find_view(db_path string, id string) !View {
	views := find_views(db_path)!
	for view in views {
		if view.id == id {
			return view
		}
	}

	return error('there is no view "${id}", the views are listed by: turnip views')
}

// view_result is the kind of a view and what its query lists, which is then
// how many rows the view has (see View.row_count).
fn view_result(db_path string, id string) !(Kind, QueryResult) {
	view := find_view(db_path, id)!
	kind := kind_of(view.kind) or { return error('"${view.kind}" is not a type') }
	result := run_query(db_path, view.query)!
	save_view_result(db_path, view, view.query, result.rows.len)!

	return kind, result
}

// print_views prints the views in the order of their tabs, with the IDs that
// "turnip view" runs them by and "turnip views" changes them by.
fn print_views(views []View) {
	mut rows := [['ID', 'TYPE', 'NAME', 'ROWS', 'MAIN']]
	for view in views {
		rows << [view.id, view.kind, view.name, if n := view.row_count {
			n.str()
		} else {
			''
		}, if view.is_main { '✓' } else { '' }]
	}
	print_table(rows, [])
}

// view_set_fields are what "turnip views" sets of a view with -set-FIELD=value.
const view_set_fields = ['name', 'query', 'main']

// check_view_sets is an error if any of the sets is not one for a view.
fn check_view_sets(sets []SetArg) ! {
	for set in sets {
		if set.field !in view_set_fields {
			return error('${set.field} of a view can not be set, only: ${view_set_fields.join(', ')}')
		}
		if set.field == 'main' && !parse_set_bool(set)! {
			return error('a view is not the main one when another is, so set main of that one')
		}
	}
}

// last_set is the last value that the sets have for a field, which is the one
// that is set.
fn last_set(sets []SetArg, field string) ?string {
	for i := sets.len - 1; i >= 0; i-- {
		if sets[i].field == field {
			return sets[i].value
		}
	}

	return none
}

// create_view adds a view of a kind with what is set: its name and its query
// (see view_query_for), which are the usual ones without them, and if it's
// the main one. Nothing is added if any of it is wrong.
fn create_view(db_path string, kind_name string, sets []SetArg) !View {
	check_view_sets(sets)!
	kind := kind_of(kind_name) or {
		return error('"${kind_name}" is not a type, they are: ${view_kinds.join(', ')}')
	}
	view := add_view(db_path, kind.name, last_set(sets, 'name') or { '' }, last_set(sets, 'query') or {
		''
	})!
	if _ := last_set(sets, 'main') {
		set_main_view(db_path, view.id)!
	}

	return find_view(db_path, view.id)
}

// update_view sets the name, the query (see view_query_for) or the main one
// of a view. Nothing is changed if any of it is wrong.
fn update_view(db_path string, id string, sets []SetArg) !View {
	check_view_sets(sets)!
	find_view(db_path, id)!
	name := last_set(sets, 'name')
	if new_name := name {
		if new_name.trim_space() == '' {
			return error('a view has to have a name')
		}
	}
	if given := last_set(sets, 'query') {
		// This is also what says that the query is wrong.
		save_view_query(db_path, id, given)!
	}
	if new_name := name {
		rename_view(db_path, id, new_name)!
	}
	if _ := last_set(sets, 'main') {
		set_main_view(db_path, id)!
	}

	return find_view(db_path, id)
}

// views_command is the arguments of turnip that change a view, or add one with
// "--add" and its kind in place of an ID.
fn views_command(db_path string, args []string, sets []SetArg) []string {
	mut command := ['views']
	if db_path != default_db_path {
		command << ['--db', db_path]
	}
	command << args
	for set in sets {
		command << '-set-${set.field}=${set.value}'
	}

	return command
}
