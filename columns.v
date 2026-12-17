module main

// The columns of a view can be added and removed in the app, which changes the
// SELECT of its query (see changed_columns). The query of a view is always a
// whole SELECT (see view_query_for).

// SelectList is where the columns of a SELECT are in its text: between start
// and end, which is the FROM (or the end of the query without one).
struct SelectList {
	start int
	end   int
	// items are the columns as they are written, such as "COUNT(*) AS n".
	items []string
}

// select_list is the columns of a query that is a SELECT, or none for any
// other query (such as one that starts with WITH). DISTINCT and ALL stay before
// them.
fn select_list(text string) ?SelectList {
	if !starts_with_word(text, ['select']) {
		return none
	}
	mut start := text.len - text.trim_left(' \t\n\r').len + 'select'.len
	rest := text[start..].trim_left(' \t\n\r')
	for word in ['distinct', 'all'] {
		if starts_with_word(rest, [word]) {
			start = text.len - rest.len + word.len
		}
	}
	end := clause_words(text, ['from'], start) or { text.len }
	items := split_items(text[start..end])
	if items.len == 0 {
		return none
	}

	return SelectList{start, end, items}
}

// split_items is the parts of a list that are between its commas, without
// those that are in quotes or parentheses, trimmed.
fn split_items(list string) []string {
	mut items := []string{}
	mut depth := 0
	mut quote := u8(0)
	mut from := 0
	for i, c in list {
		if quote != 0 {
			if c == quote {
				quote = 0
			}
		} else if c == `'` || c == `"` {
			quote = c
		} else if c == `(` {
			depth++
		} else if c == `)` {
			depth--
		} else if c == `,` && depth == 0 {
			items << list[from..i].trim_space()
			from = i + 1
		}
	}
	last := list[from..].trim_space()
	if last != '' {
		items << last
	}

	return items.filter(it != '')
}

// ColumnChange is a change of the columns of a query: a column that is added
// (at the end), removed, or moved after another (or to the start, after none).
struct ColumnChange {
	add    string
	remove string
	move   string
	after  string
}

// changed_columns is the query of a view with a change of its columns, as a
// whole SELECT, or none when the columns of its SELECT can't be changed: it
// isn't a SELECT, or they aren't the columns of the result (columns), one each,
// other than one that is all of them ("*"). A column is the one of the result
// that has the name. The last column can't be removed, and what changes
// nothing (such as adding what is already there) is none.
fn changed_columns(query string, columns []string, change ColumnChange) ?string {
	text := query
	list := select_list(text)?
	mut items := list.items.clone()
	if items.len != columns.len {
		// What is all of them is each of them, by their names.
		if !items.any(it == '*') {
			return none
		}
		items = columns.clone()
	}
	mut names := columns.clone()
	if change.remove != '' {
		i := names.index(change.remove)
		if i < 0 || items.len < 2 {
			return none
		}
		items.delete(i)
		names.delete(i)
	}
	if change.add != '' {
		if change.add in names {
			return none
		}
		items << change.add
		names << change.add
	}
	if change.move != '' {
		i := names.index(change.move)
		if i < 0 || change.move == change.after {
			return none
		}
		item := items[i]
		items.delete(i)
		names.delete(i)
		to := if change.after == '' { 0 } else { names.index(change.after) + 1 }
		if to == 0 && change.after != '' {
			return none
		}
		if to == i {
			return none
		}
		items.insert(to, item)
	}
	region := text[list.start..list.end]
	before := region[..region.len - region.trim_left(' \t\n\r').len]
	after := region[region.trim_right(' \t\n\r').len..]

	return text[..list.start] + before + items.join(', ') + after + text[list.end..]
}

// sorted_query is the query of a view in the order of a column, which is
// instead of the ORDER BY that it has (or the usual one). DESC is from the
// largest. Only the ORDER BY is changed (or added), so the query keeps its form:
// a WHERE stays a WHERE, and a SELECT stays the same SELECT. The ORDER BY is
// before a LIMIT, an OFFSET or a FETCH.
fn sorted_query(query string, column string, desc bool) string {
	text := query.trim_space()
	order := 'ORDER BY ${column}${if desc { ' DESC' } else { '' }}'
	limit := clause_words(text, ['limit', 'offset', 'fetch'], 0)
	if start := clause_words(text, ['order'], 0) {
		end := limit or { text.len }
		rest := text[end..]

		return text[..start] + order + if rest == '' { '' } else { ' ' + rest }
	}
	if end := limit {
		before := text[..end].trim_right(' \t\n\r')
		return if before == '' {
			order + ' ' + text[end..]
		} else {
			before + '\n' + order + ' ' + text[end..]
		}
	}
	if text == '' {
		return order
	}

	return text + '\n' + order
}

// filtered_query is the query of a view with only the rows where a column has
// text in it, ignoring case: "column ILIKE '%text%'" (see with_condition).
fn filtered_query(query string, column string, text string) string {
	return with_condition(query, '${column} ILIKE ${sql_text('%' + text + '%')}')
}

// with_condition is a query with only the rows that a condition is true of.
// The condition is put at the start of its WHERE, so "WHERE " is
// "WHERE condition AND ", or it's a WHERE of its own (before a GROUP BY, an
// ORDER BY and the rest) when the query has none. A WHERE that is only "true"
// (as the default queries have, see Kind.app_query) is the condition instead.
// Only that is changed, so the rest of the query stays as it was written. A
// WHERE that has an OR is put in parentheses so that the condition applies to
// all of it.
fn with_condition(query string, condition string) string {
	full := query.trim_space()
	rest_words := ['group', 'having', 'window', 'order', 'limit', 'offset', 'fetch']
	if where := clause_words(full, ['where'], 0) {
		start := where + 'where'.len
		end := clause_words(full, rest_words, start) or { full.len }
		existing := full[start..end].trim_space()
		after := if existing.to_lower() == 'true' {
			''
		} else if _ := clause_words(existing, ['or'], 0) {
			' AND (${existing})'
		} else {
			' AND ${existing}'
		}
		rest := full[end..]

		return full[..where] + 'WHERE ${condition}${after}' + if rest == '' {
			''
		} else {
			'\n' + rest
		}
	}
	from := clause_words(full, ['from'], 0) or { 0 }
	if end := clause_words(full, rest_words, from) {
		before := full[..end].trim_right(' \t\n\r')
		if before == '' {
			return 'WHERE ${condition}\n' + full[end..]
		}

		return before + '\nWHERE ${condition}\n' + full[end..]
	}

	return full.trim_right(' \t\n\r') + '\nWHERE ${condition}'
}
