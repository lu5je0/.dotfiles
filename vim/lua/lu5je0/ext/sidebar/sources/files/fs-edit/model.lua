-- fs-edit model layer: a virtual tree is the single source of truth and the
-- buffer is a projection of it.
--
--   disk snapshot (immutable facts)      working tree (nodes / elements)
--     disk[id] = { path, name, type }      entity node: origin == id
--     minted lazily while scanning         copy node:   origin == some disk id
--                                          create:      transient, origin == nil
--
--   reconcile(lines): parse the buffer and merge it into the working tree.
--     * a line with a known id claims its node (name/position update);
--       duplicated ids become transient copy elements (yy+p before <CR>).
--     * a folded header selects an immutable list of hidden items. Undo
--       restores the selected version along with the visible text.
--   diff(): snapshot vs working tree -> create/delete/move/copy actions.
--
-- Nodes persist across reconciles (undo re-claims them together with their
-- subtree state). Transient elements are rebuilt from text on every pass.
local tree = require('lu5je0.ext.sidebar.sources.files.tree')
local guard = require('lu5je0.ext.sidebar.sources.files.fs-edit.guard')
local fmt = require('lu5je0.ext.sidebar.sources.files.fs-edit.format')

local parse_line = fmt.parse_line
local format_line = fmt.format_line

local M = {}

function M.new(root_dir)
  return {
    root_dir = root_dir,
    next_id = 1,
    disk = {},     -- id -> { path, name, type, tracked }
    by_path = {},  -- disk path -> id
    nodes = {},    -- id -> persistent node (entity or copy); survives detach for undo
    folds = {},    -- header id -> { id = directory id, items = hidden rows }
    root = { kind = 'root', type = 'directory', name = '', expanded = true, loaded = false, children = {} },
    id_order = {}, -- ids in last known render order (delete-sign anchoring)
  }
end

local function alloc(model)
  local id = model.next_id
  model.next_id = id + 1
  return id
end

-- Register a disk fact. Reused per path so an entry keeps one id for the
-- session. `tracked` is set only when the entry is materialized as an entity
-- node in the tree: only tracked ids may ever produce delete actions.
function M.mint_disk(model, path, name, entry_type)
  local id = model.by_path[path]
  if id then return id end
  id = model.saved_ids and model.saved_ids[path] or alloc(model)
  local parent = model.by_path[vim.fs.dirname(path)]
  local stat = vim.uv.fs_lstat(path)
  local identity = guard.identity(stat)
  local directory
  if entry_type == 'directory' then
    directory = stat and stat.type == 'directory' and identity or guard.identity(vim.uv.fs_stat(path))
  end
  model.disk[id] = {
    path = path, name = name, type = entry_type, parent = parent, tracked = false,
    identity = identity, directory = directory,
  }
  model.by_path[path] = id
  return id
end

function M.origin_of(node)
  if node.kind == 'copy' then return node.origin end
  return node.id
end

-- Store only the rows this fold removes. Nested folds reference earlier
-- versions, and disk children loaded later come from their original listing.
-- Names and membership must not alias mutable working nodes.
local empty = {}
local function snapshot(children, first)
  if (first or 1) > #children then return empty end
  local items = {}
  for i = first or 1, #children do
    local c = children[i]
    local skip = c.expanded == false and #(c.folded_children or c.children) or 0
    items[#items + 1] = {
      claims = c.id, copy_of = c.src_id, ghost = c.kind == 'ghost',
      name = c.name, is_dir = c.type == 'directory',
      expanded = c.expanded, fold_id = c.fold_id,
      children = snapshot(c.children, skip + 1),
    }
  end
  return items
end

local function hidden_items(model, node, item)
  if item.fold_id then return model.folds[item.fold_id].items end
  if node.loaded and not node.initial_items then node.initial_items = snapshot(node.children) end
  return node.initial_items or empty
end

-- Scan a directory from disk into entity child nodes. `node` must be the
-- root or an entity dir node; children replace any previous (unloaded) state.
function M.scan_children(model, node, entries)
  local dir_path = node.kind == 'root' and model.root_dir or model.disk[node.id].path
  node.fold_id, node.folded_children, node.initial_items = nil, nil, nil
  node.children = {}
  for _, entry in ipairs(entries or tree.scan_dir(dir_path)) do
    local id = M.mint_disk(model, entry.abs_path, entry.name, entry.type)
    model.disk[id].tracked = true
    model.disk[id].is_symlink = entry.is_symlink
    local child = {
      kind = 'entity', id = id, name = entry.name, type = entry.type,
      expanded = false, loaded = false, children = {},
    }
    model.nodes[id] = child
    node.children[#node.children + 1] = child
  end
  node.loaded = true
  if node.kind ~= 'root' then node.initial_items = snapshot(node.children) end
  return node.children
end

-- Reset every previously loaded level. Replacing only direct children would
-- orphan tracked grandchildren and turn a reset into delete actions.
function M.reset_children(model, node)
  local loaded = {}
  for id, n in pairs(model.nodes) do
    if n.kind == 'entity' and n.loaded then loaded[id] = true end
  end
  local function reset(parent)
    for _, child in ipairs(M.scan_children(model, parent)) do
      if loaded[child.id] then reset(child) end
    end
  end
  reset(node)
end

-- Deep-copy `src` (an entity or copy node) into a fresh persistent copy node.
-- Materialized subtrees are copied structurally (preserving pending edits);
-- self-references (a copy of X pasted inside X) are skipped like before.
function M.mint_copy(model, src, name)
  local function clone(from, new_name)
    local origin = from.kind == 'create' and nil or M.origin_of(from)
    local node
    if from.kind == 'create' then
      node = { kind = 'create', name = new_name, type = from.type, children = {} }
    else
      node = {
        kind = 'copy', id = alloc(model), origin = origin,
        name = new_name, type = from.type,
        expanded = false, loaded = from.loaded, children = {},
      }
      model.nodes[node.id] = node
    end
    if from.type == 'directory' and (from.loaded or #from.children > 0) then
      -- A never-opened folder can already have indented additions. Load
      -- the disk entries into the copy before appending those edits.
      local children = from.children
      if node.kind == 'copy' and not from.loaded then M.ensure_loaded(model, node) end
      for _, c in ipairs(children) do
        -- An independent copy can contain the original. Only the pasted
        -- reference to this very node would reproduce itself recursively.
        if c ~= src and c.src_id ~= src.id then
          node.children[#node.children + 1] = clone(c, c.name)
        end
      end
      node.loaded = true
      node.initial_items = snapshot(node.children)
    end
    return node
  end
  return clone(src, name)
end

-- Expand support: make sure a dir node has children materialized.
-- Entity dirs scan their disk path; copy dirs clone from their origin's disk.
function M.ensure_loaded(model, node)
  if node.loaded then return end
  if node.kind == 'entity' or node.kind == 'root' then
    M.scan_children(model, node)
    return
  end
  -- copy dir never expanded: materialize children as copy nodes from disk
  node.fold_id, node.folded_children, node.initial_items = nil, nil, nil
  node.children = {}
  local src_dk = model.disk[node.origin]
  if src_dk then
    local entries = tree.scan_dir(src_dk.path)
    local original = model.nodes[node.origin]
    if original and not original.loaded then
      -- The original and copy must start from the same listing, including
      -- when the user later puts the edited copy back at the original path.
      local additions = original.children
      M.scan_children(model, original, entries)
      original.folded_children = original.children
      original.children = vim.list_extend(vim.list_extend({}, original.children), additions)
    end
    for _, entry in ipairs(entries) do
      local child_origin = M.mint_disk(model, entry.abs_path, entry.name, entry.type)
      local child = {
        kind = 'copy', id = alloc(model), origin = child_origin,
        name = entry.name, type = entry.type,
        expanded = false, loaded = false, children = {},
      }
      model.nodes[child.id] = child
      node.children[#node.children + 1] = child
    end
  end
  node.loaded = true
  node.initial_items = snapshot(node.children)
end

-- ---------------------------------------------------------------------------
-- reconcile
-- ---------------------------------------------------------------------------

-- Parse buffer lines into an item forest (depth-stack, '/'-segment splitting
-- for id-less creates), then merge into the working tree.
local function parse_items(model, lines)
  local root_item = { children = {}, depth = -1 }
  local stack = { root_item }
  local occurrences = {}
  for lnum, line in ipairs(lines) do
    if line ~= '' and line:match('%S') then
      local id, name, depth, is_dir, expanded, fold_id = parse_line(line, model.folds)
      if id or name ~= '' then
        while #stack > 1 and stack[#stack].depth >= depth do
          table.remove(stack)
        end
        local parent = stack[#stack]
        if id then
          local item = {
            line_nr = lnum, id = id, depth = depth, is_dir = is_dir,
            expanded = expanded, fold_id = fold_id,
            name = is_dir and name:sub(1, -2) or name,
            parent = parent, children = {},
          }
          parent.children[#parent.children + 1] = item
          local occ = occurrences[id]
          if not occ then occ = {}; occurrences[id] = occ end
          occ[#occ + 1] = item
          local node = model.nodes[id]
          if is_dir or (node and node.type == 'directory') then
            stack[#stack + 1] = item
          end
        elseif name ~= '' then
          -- id-less create; "a/b/c" nests intermediate dirs
          local segs = {}
          for seg in name:gmatch('[^/]+') do segs[#segs + 1] = seg end
          local container = parent
          for si, seg in ipairs(segs) do
            local seg_dir = si < #segs or is_dir
            local item = {
              line_nr = lnum, depth = depth, is_dir = seg_dir, name = seg,
              create = true, parent = container, children = {},
            }
            container.children[#container.children + 1] = item
            container = item
          end
          if container.is_dir then
            container.depth = depth
            stack[#stack + 1] = container
          end
        end
      end
    end
  end
  return root_item, occurrences
end

-- Annotate item working paths (independent of entity/copy resolution).
local function annotate_item_paths(root_item, root_dir)
  local function walk(item, ppath)
    for _, it in ipairs(item.children) do
      it.wpath = ppath .. '/' .. it.name
      walk(it, it.wpath)
    end
  end
  walk(root_item, root_dir)
end

-- Keep the original in place when possible. When a renamed directory
-- header is duplicated, keep its visible children with the original.
local function original_item(model, node, items, occurrences)
  if #items == 1 then return items[1] end
  local dk = model.disk[node.id]
  if dk then
    local parent_id = dk.parent
    local carried, sibling
    for _, it in ipairs(items) do
      if it.wpath == dk.path then return it end
      local same_parent = parent_id and it.parent.id == parent_id and #occurrences[parent_id] == 1
      if same_parent or (not parent_id and it.parent.depth == -1) then
        if it.name == dk.name then carried = it end
        -- Prefer the local rename in a sibling swap over a copy elsewhere.
        local parent_path = parent_id and model.disk[parent_id].path or model.root_dir
        if model.by_path[parent_path .. '/' .. it.name] then sibling = it end
      end
    end
    if carried or sibling then return carried or sibling end
  end
  if node.type == 'directory' then
    local populated
    for _, it in ipairs(items) do
      if #it.children > 0 then
        if populated then populated = nil break end
        populated = it
      end
    end
    if populated then return populated end
  end
  if node.kind == 'copy' or node.type == 'directory' then return items[1] end
  return items[#items]
end

local function resolve_occurrences(model, occurrences)
  -- Decide visibility from the incoming headers, not the previous render.
  -- A folded header owns its hidden subtree even if its IDs are pasted
  -- elsewhere or the enclosing folder is being reopened in this edit.
  local originals, hidden = {}, {}
  local function reserve(items)
    for _, item in ipairs(items) do
      local id = item.claims
      if id and not hidden[id] then
        hidden[id] = true
        if item.is_dir and item.expanded == false then reserve(hidden_items(model, model.nodes[id], item)) end
      end
      if #item.children > 0 then reserve(item.children) end
    end
  end
  for id, items in pairs(occurrences) do
    local node = model.nodes[id]
    if node then
      local item = original_item(model, node, items, occurrences)
      originals[id] = item
      local folded = item.expanded == false or (item.expanded == nil and not node.expanded and #item.children == 0)
      if node.type == 'directory' and folded then reserve(hidden_items(model, node, item)) end
    end
  end
  for id, items in pairs(occurrences) do
    local node = model.nodes[id]
    for _, it in ipairs(items) do
      if not node then
        it.ghost = true
      elseif not hidden[id] and it == originals[id] then
        it.claims = id
      else
        it.copy_of = id
      end
    end
  end
end

function M.reconcile(model, lines)
  local root_item, occurrences = parse_items(model, lines)
  annotate_item_paths(root_item, model.root_dir)
  resolve_occurrences(model, occurrences)

  local by_line = {}
  local function build(items, out_children)
    for _, it in ipairs(items) do
      local elem
      if it.claims then
        local node = model.nodes[it.claims]
        node.name = it.name
        if node.type == 'directory' then
          if it.expanded ~= nil then
            node.expanded = it.expanded
            node.fold_id = it.fold_id
          end
          if it.expanded == false then
            -- A '-' header only exposes newly indented rows. Start each
            -- reconcile from the same hidden list, never the previous merge.
            local stash = {}
            build(hidden_items(model, node, it), stash)
            node.folded_children = stash
            node.children = stash
            if #it.children > 0 then
              node.children = vim.list_extend({}, node.folded_children)
              build(it.children, node.children)
            end
          elseif #it.children > 0 then
            node.expanded = true
            node.loaded = true
            local newc = {}
            build(it.children, newc)
            node.children = newc
          elseif node.expanded and node.loaded then
            -- expanded but no child lines: everything under it was deleted
            node.children = {}
          end
        end
        elem = node
      elseif it.copy_of then
        local src = model.nodes[it.copy_of]
        elem = {
          kind = 'copy', src_id = src.id, origin = M.origin_of(src),
          name = it.name, type = src.type, children = {},
        }
        build(it.children, elem.children)
      elseif it.ghost then
        elem = {
          kind = 'ghost', name = it.name, type = it.is_dir and 'directory' or 'file',
          children = {},
        }
        build(it.children, elem.children)
      else
        elem = {
          kind = 'create', name = it.name, type = it.is_dir and 'directory' or 'file',
          children = {},
        }
        build(it.children, elem.children)
      end
      out_children[#out_children + 1] = elem
      if it.line_nr and not by_line[it.line_nr] then
        by_line[it.line_nr] = elem
      end
    end
  end

  local new_children = {}
  build(root_item.children, new_children)
  model.root.children = new_children
  return { by_line = by_line }
end

-- ---------------------------------------------------------------------------
-- diff
-- ---------------------------------------------------------------------------

-- Compare snapshot facts with the working tree. Also annotates every element
-- with `wpath` (first visit wins) and returns the reachable set for delete
-- detection.
--
-- A persistent node can be referenced from more than one position (claimed at
-- a visible line while a collapsed stash still holds it). Per entity node:
-- a position at its disk path keeps the original (other positions are
-- copies); otherwise the last position is the move target, earlier ones are
-- copies. This is the tree-level form of the yy+p keep-original/last-wins
-- rule that resolve_occurrences applies to textual duplicates.
function M.diff(model)
  local acts = {}
  local reachable = {}
  local positions = {}     -- entity node -> ordered list of distinct wpaths
  local annotated = {}
  local needed_parents = {}

  local function walk1(elem, ppath)
    local wpath = ppath .. '/' .. elem.name
    if not annotated[elem] then
      annotated[elem] = true
      elem.wpath = wpath
    end
    reachable[elem] = true
    local source = model.disk[elem.origin or elem.id]
    local parent = source and source.parent
    while parent and not needed_parents[parent] do
      needed_parents[parent] = true
      parent = model.disk[parent].parent
    end
    if elem.kind == 'entity' then
      local plist = positions[elem]
      if not plist then plist = {}; positions[elem] = plist end
      local seen_pos = false
      for _, p in ipairs(plist) do
        if p == wpath then seen_pos = true break end
      end
      if not seen_pos then plist[#plist + 1] = wpath end
    end
    for _, c in ipairs(elem.children) do walk1(c, wpath) end
  end
  for _, c in ipairs(model.root.children) do walk1(c, model.root_dir) end

  local move_target, dir_targets = {}, {}
  for node, plist in pairs(positions) do
    local dk = model.disk[node.id]
    if dk then
      local target = plist[#plist]
      for _, p in ipairs(plist) do
        if p == dk.path then target = p break end
      end
      move_target[node] = target
      if node.type == 'directory' then
        dir_targets[dk.path] = target
      end
    end
  end

  -- If B replaces A while rows from the old A are still needed, both
  -- versions may contain "A/x". Give the outgoing tree a distinct path
  -- until its readers finish. Never stage a surviving directory twice.
  local displaced = {}
  for node, target in pairs(move_target) do
    local id = model.by_path[target]
    local dk = model.disk[id]
    if needed_parents[id] and dk.tracked and not dk.is_symlink and not move_target[model.nodes[id]]
      and dk.parent == model.disk[node.id].parent and node.type == 'directory' then
      local tmp = target .. '.fs-edit-swap-dir-' .. id
      local stage = { name = 'move', src = target, dst = tmp, _provides_tmp = tmp }
      displaced[id], dir_targets[target] = stage, tmp
      acts[#acts + 1] = stage
    end
  end

  -- Read from the location established by the closest surviving original
  -- parent. This also covers children that keep their spelling while two
  -- ancestor directories trade names.
  local function project_source(dk)
    local parent_id = dk.parent
    while parent_id do
      local parent = model.disk[parent_id]
      local target = dir_targets[parent.path]
      if target == parent.path then break end
      if displaced[parent_id] then return target .. dk.path:sub(#parent.path + 1) end
      if target then return target .. dk.path:sub(#parent.path + 1), target end
      parent_id = parent.parent
    end
    return dk.path
  end

  -- Skipping a same-path write also requires retaining its source and any
  -- enclosing directories that would otherwise be deleted recursively.
  local function retain(id)
    while id do
      local node = model.nodes[id]
      if node and reachable[node] then break end
      if node then reachable[node] = true end
      id = model.disk[id].parent
    end
  end

  local keep_sources = {}
  local function keep_bulk(id)
    local node = model.nodes[id]
    if not node then return end
    reachable[node] = true
    for _, item in ipairs(node.initial_items or empty) do keep_bulk(item.claims) end
  end

  local function emit(name, dk, dst)
    local src, moved_parent = project_source(dk)
    if src == dst then
      retain(dk.parent)
      if name == 'copy' then
        keep_sources[src] = true
        keep_bulk(model.by_path[dk.path])
      end
    else
      acts[#acts + 1] = { name = name, src = src, dst = dst, _moved_parent = moved_parent }
    end
  end

  local copy_emitted, implicit_dirs = {}, {}
  local function walk2(elem, ppath)
    local wpath = ppath .. '/' .. elem.name
    -- An existing row can spell "A/y" without a separate row for A.
    -- Those components are still directories in the requested tree.
    if elem.name:find('/', 1, true) then
      for i in elem.name:gmatch('()/') do
        implicit_dirs[ppath .. '/' .. elem.name:sub(1, i - 1)] = true
      end
    end
    if elem.kind == 'entity' then
      local dk = model.disk[elem.id]
      if dk then
        emit(move_target[elem] == wpath and 'move' or 'copy', dk, wpath)
      end
    elseif elem.kind == 'copy' then
      if elem.id and copy_emitted[elem] then
        -- stale extra reference to a persistent copy node
      else
        if elem.id then copy_emitted[elem] = true end
        local src_dk = elem.origin and model.disk[elem.origin]
        if elem.type == 'directory' and elem.loaded then
          local original = model.nodes[elem.origin]
          if src_dk and not move_target[original] and project_source(src_dk) == wpath then
            retain(elem.origin)
          else
            acts[#acts + 1] = { name = 'create', dst = wpath .. '/' }
          end
        elseif src_dk then
          emit('copy', src_dk, wpath)
        else
          acts[#acts + 1] = { name = 'create',
            dst = elem.type == 'directory' and (wpath .. '/') or wpath }
        end
      end
    elseif elem.kind == 'create' then
      -- Re-entering a loaded directory's name without its ID still gives
      -- a complete child list. Reconcile those children in place so their
      -- sources survive. Never apply this rule through a directory link.
      if elem.type == 'directory' then
        local id = model.by_path[wpath]
        local old = model.nodes[id]
        if old and old.loaded and not move_target[old] and not model.disk[id].is_symlink
          and project_source(model.disk[id]) == wpath then
          retain(id)
        end
      end
      acts[#acts + 1] = { name = 'create',
        dst = elem.type == 'directory' and (wpath .. '/') or wpath }
    end
    for _, c in ipairs(elem.children) do walk2(c, wpath) end
  end
  for _, c in ipairs(model.root.children) do walk2(c, model.root_dir) end

  for _, action in ipairs(acts) do
    if action.name == 'move' and keep_sources[action.src] then action.name = 'copy' end
  end

  if next(implicit_dirs) then
    for id, dk in pairs(model.disk) do
      if dk.type == 'directory' and dk.tracked and not dir_targets[dk.path] and implicit_dirs[project_source(dk)] then
        retain(id)
      end
    end
  end

  for id, node in pairs(model.nodes) do
    if node.kind == 'entity' and not reachable[node] then
      local dk = model.disk[id]
      if dk and dk.tracked then
        -- Delete only the topmost missing entry. Descending through a
        -- directory symlink here would delete files in its target.
        local parent = model.nodes[dk.parent]
        if displaced[id] then
          local stage = displaced[id]
          acts[#acts + 1] = { name = 'delete', src = stage.dst, _after_action = stage }
        elseif not parent or reachable[parent] then
          emit('delete', dk)
        end
      end
    end
  end

  local seen = {}
  local deduped = {}
  for _, a in ipairs(acts) do
    local key = a.name .. '\0' .. (a.src or '') .. '\0' .. (a.dst or '')
    if not seen[key] then
      seen[key] = true
      deduped[#deduped + 1] = a
    end
  end
  return deduped, reachable
end

-- Duplicate names under the same parent (includes stashed children).
function M.check_dupes(model)
  local seen, dupes = {}, {}
  local function walk(elem, ppath)
    local key = ppath .. '/' .. elem.name
    if elem.name ~= '' then
      if seen[key] then
        dupes[#dupes + 1] = elem.name
      else
        seen[key] = true
      end
    end
    for _, c in ipairs(elem.children) do walk(c, key) end
  end
  for _, c in ipairs(model.root.children) do walk(c, model.root_dir) end
  return dupes
end

function M.has_pending(model, lines)
  M.reconcile(model, lines)
  local acts = M.diff(model)
  if #acts > 0 then return true end
  return #M.check_dupes(model) > 0
end

-- True when a collapsed dir's hidden subtree contains pending edits
-- (requires wpath annotations from a prior diff()).
function M.has_hidden_pending(model, node)
  local function walk(elem)
    if elem.kind ~= 'entity' then return true end
    local dk = model.disk[elem.id]
    if dk and elem.wpath and elem.wpath ~= dk.path then return true end
    for _, c in ipairs(elem.children) do
      if walk(c) then return true end
    end
    return false
  end
  for _, c in ipairs(node.children) do
    if walk(c) then return true end
  end
  return false
end

-- ---------------------------------------------------------------------------
-- rendering
-- ---------------------------------------------------------------------------

local function element_line(elem, depth)
  local indent = string.rep('  ', depth)
  local name = elem.name .. (elem.type == 'directory' and '/' or '')
  local id = elem.fold_id or elem.id or elem.src_id
  if id then
    local expanded
    if elem.type == 'directory' then expanded = elem.expanded == true end
    return format_line(indent, id, name, expanded)
  end
  return indent .. name
end

-- Visible rows below a header, including edits indented below folded children.
local function render_children_lines(children, depth)
  local lines, ids = {}, {}
  local function walk(children, d, first)
    for i = first or 1, #children do
      local c = children[i]
      lines[#lines + 1] = element_line(c, d)
      if c.id then ids[#ids + 1] = c.id end
      if c.type == 'directory' then
        if c.expanded then
          walk(c.children, d + 1)
        elseif c.folded_children then
          walk(c.children, d + 1, #c.folded_children + 1)
        end
      end
    end
  end
  walk(children, depth)
  return lines, ids
end

function M.collapse(model, node)
  node.fold_id = alloc(model)
  model.folds[node.fold_id] = { id = node.id, items = snapshot(node.children) }
  node.folded_children = node.children
  node.expanded = false
  return node.fold_id
end

function M.expand(model, node, depth)
  M.ensure_loaded(model, node)
  node.folded_children = node.folded_children or node.children
  node.fold_id = nil
  node.expanded = true
  -- Insert only the missing rows. Any indented additions are already visible.
  return render_children_lines(node.folded_children, depth)
end

-- Full buffer render; rebuilds id_order from the visible walk.
function M.render_all(model)
  local lines, ids = render_children_lines(model.root.children, 0)
  model.id_order = ids
  return lines
end

-- ---------------------------------------------------------------------------
-- lifecycle
-- ---------------------------------------------------------------------------

-- Fresh snapshot of the root dir, expanding every dir whose path is in
-- `expanded_paths` (recursively).
function M.rebuild(model, expanded_paths, saved_ids)
  -- Registers outlive the undo history. Only a verified survivor may
  -- reuse its old ID. New entries and fold versions keep counting up.
  model.root_identity = guard.identity(vim.uv.fs_stat(model.root_dir))
  model.saved_ids = saved_ids
  model.disk = {}
  model.by_path = {}
  model.nodes = {}
  model.folds = {}
  model.root = { kind = 'root', type = 'directory', name = '', expanded = true, loaded = false, children = {} }
  model.id_order = {}
  M.scan_children(model, model.root)
  local function expand_marked(node)
    for _, c in ipairs(node.children) do
      if c.type == 'directory' and expanded_paths[model.disk[c.id].path] then
        c.expanded = true
        M.scan_children(model, c)
        expand_marked(c)
      end
    end
  end
  if expanded_paths then expand_marked(model.root) end
end

-- Paths of currently expanded, reachable entity dirs (post-save these are the
-- new disk paths).
function M.expanded_paths(model)
  local out, ids = {}, {}
  local function walk(elem, ppath)
    local wpath = ppath .. '/' .. elem.name
    if elem.id and elem.wpath == wpath then ids[wpath] = elem.id end
    if elem.type == 'directory' and elem.expanded then
      out[wpath] = true
    end
    for _, c in ipairs(elem.children) do walk(c, wpath) end
  end
  for _, c in ipairs(model.root.children) do walk(c, model.root_dir) end
  return out, ids
end

-- Anchoring info for deleted entries: each { id, path, row, before }.
-- `row` is the 1-based visible line of the nearest surviving neighbor in
-- id_order (`before` = neighbor precedes the deleted entry), nil if none.
function M.deleted_entries(model, rec, reachable)
  local id_line = {}
  for lnum, elem in pairs(rec.by_line) do
    if elem.id and (not id_line[elem.id] or lnum < id_line[elem.id]) then
      id_line[elem.id] = lnum
    end
  end
  local out = {}
  for idx, oid in ipairs(model.id_order) do
    local node = model.nodes[oid]
    local dk = model.disk[oid]
    if dk and dk.tracked and node and node.kind == 'entity' and not reachable[node] then
      local row
      for k = idx - 1, 1, -1 do
        local l = id_line[model.id_order[k]]
        if l then row = l break end
      end
      local before = row ~= nil
      if not row then
        for k = idx + 1, #model.id_order do
          local l = id_line[model.id_order[k]]
          if l then row = l break end
        end
      end
      out[#out + 1] = { id = oid, path = dk.path, row = row, before = before }
    end
  end
  return out
end

return M
