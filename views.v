module main

import elliotchance.vsql.vsql

// views_table has the tabs of the app. A view is a kind of thing (such as
// "mixes") with a filter, and tab_order is where its tab is. The one that is_main
// is the tab that the app opens with. The views only exist in the database.
const views_table = 'CREATE TABLE views (
	id VARCHAR NOT NULL,
	kind VARCHAR NOT NULL,
	name VARCHAR NOT NULL,
	query VARCHAR NOT NULL,
	tab_order INTEGER NOT NULL,
	is_main BOOLEAN NOT NULL,
	PRIMARY KEY (id)
)'

// view_kinds are the kinds of thing that a view can be of, in the order of the
// views of a new database.
const view_kinds = ['genres', 'groupings', 'artists', 'mixes', 'tracklists', 'tracks']

// main_kind is the view that is the main one in a new database.
const main_kind = 'mixes'

// View is a tab of the app.
struct View {
	id string
	// kind is one of view_kinds.
	kind string
	name string
	// query is the filter of the view, which is empty for everything.
	query   string
	order   int
	is_main bool
}

// path is where the view is in the app.
fn (v View) path() string {
	return '/views/${v.id}'
}

// add_default_views adds a view of everything for each kind to a new database.
fn add_default_views(mut db vsql.Connection) ! {
	mut ids := map[string]bool{}
	for i, kind in view_kinds {
		insert_view(mut db, View{
			id:      new_id(mut ids)
			kind:    kind
			name:    kind.capitalize()
			order:   i + 1
			is_main: kind == main_kind
		})!
	}
}

fn insert_view(mut db vsql.Connection, view View) ! {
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
fn read_views(mut db vsql.Connection) ![]View {
	mut views := []View{}
	for row in db.query('SELECT id, kind, name, query, tab_order, is_main FROM views')! {
		views << View{
			id:      row.get_string('ID')!
			kind:    row.get_string('KIND')!
			name:    row.get_string('NAME')!
			query:   row.get_string('QUERY')!
			order:   int(row.get('TAB_ORDER')!.int_value())
			is_main: is_loved(row.get('IS_MAIN')!)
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
// kind, with a number if there is already a view with that name. The query has
// to be a filter of the kind.
fn add_view(db_path string, kind string, name string, query string) !View {
	page := page_of_kind(kind) or { return error('"${kind}" is not a type of tab') }
	parse_filter([query], page.schema)!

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
		id:      new_id(mut ids)
		kind:    kind
		name:    if name.trim_space() == '' {
			new_view_name(views, kind.capitalize())
		} else {
			name.trim_space()
		}
		query:   query.trim_space()
		order:   if views.len == 0 { 1 } else { views.last().order + 1 }
		is_main: views.len == 0
	}
	insert_view(mut db, view)!

	return view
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

// save_view_query changes the filter of a view, which has to be a filter of
// its kind.
fn save_view_query(db_path string, id string, query string) ! {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	views := read_views(mut db)!.filter(it.id == id)
	if views.len == 0 {
		return error('there is no tab ${id}')
	}
	page := page_of_kind(views[0].kind) or {
		return error('"${views[0].kind}" is not a type of tab')
	}
	parse_filter([query], page.schema)!

	mut update := db.prepare('UPDATE views SET query = ? WHERE id = ?')!
	update.query({
		'?1': vsql.new_varchar_value(query.trim_space())
		'?2': vsql.new_varchar_value(id)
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

fn write_main_view(mut db vsql.Connection, id string) ! {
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

// target_view is the view that a link to a kind of thing goes to: the first one
// of everything of that kind, or else the first one of that kind.
fn target_view(views []View, kind string) ?View {
	of_kind := views.filter(it.kind == kind)
	for view in of_kind {
		if view.query == '' {
			return view
		}
	}
	if of_kind.len > 0 {
		return of_kind[0]
	}

	return none
}
