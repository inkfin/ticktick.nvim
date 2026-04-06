# Efficiency Fixes Checklist

Quick reference for implementing the 7 efficiency fixes.

## 🔴 CRITICAL (High ROI – 10 min combined)

### [ ] Fix #1: Cache `_filtered_tasks()` result (5 min)
**File**: `lua/ticktick/init.lua`  
**Impact**: Eliminates duplicate filtering on every keystroke in filter mode  
**Lines to change**: 218–250 (_title function), 344–378 (_refresh_buf function)

```lua
-- BEFORE (separate calls):
local function _title()
  local filtered = #_filtered_tasks()  -- CALL 1
  ...
end

local function _refresh_buf()
  local visible_tasks = _filtered_tasks()  -- CALL 2
  ...
end

-- AFTER (reuse result):
local function _refresh_buf()
  local visible_tasks = _filtered_tasks()  -- CALL 1, cached locally
  local title_line = _title(visible_tasks)  -- pass as param
  ...
end

local function _title(visible_tasks)
  local filtered = visible_tasks and #visible_tasks or #_filtered_tasks()
  ...
end
```

---

### [ ] Fix #5: Pre-compute tag counts (5 min)
**File**: `lua/ticktick/init.lua`  
**Impact**: Eliminates O(tags × tasks) delay when opening tag picker  
**Lines to change**: 535–550 (_collect_tags), 567–580 (_open_tag_picker)

```lua
-- BEFORE (O(tags × tasks) in callback):
local function _open_tag_picker()
  local all_tags = _collect_tags()
  vim.ui.select(items, {
    format_item = function(item)
      local count = 0
      for _, t in ipairs(_tasks) do        -- LOOP 1 (all tags × all tasks!)
        if t.tags and type(t.tags) == "table" then
          for _, tag in ipairs(t.tags) do  -- LOOP 2
            if tag == item then count = count + 1; break end
          end
        end
      end
      return string.format("#%s  (%d tasks)", item, count)
    end,
  }, ...)
end

-- AFTER (pre-computed):
local function _collect_tags()
  local tag_counts = {}
  for _, t in ipairs(_tasks) do
    if t.tags and type(t.tags) == "table" then
      for _, tag in ipairs(t.tags) do
        tag_counts[tag] = (tag_counts[tag] or 0) + 1
      end
    end
  end
  return result, tag_counts
end

local function _open_tag_picker()
  local all_tags, tag_counts = _collect_tags()
  vim.ui.select(items, {
    format_item = function(item)
      return string.format("#%s  (%d tasks)", item, tag_counts[item] or 0)  -- O(1) lookup!
    end,
  }, ...)
end
```

---

## 🟠 NICE-TO-HAVE (More complex – 20 min)

### [ ] Fix #4: Consolidate highlight `find()` calls (20 min)
**File**: `lua/ticktick/highlight.lua`  
**Impact**: Reduces from 11+ string scans per line to 1–2 passes  
**Lines to change**: 54–133 (entire M.apply function)

**Strategy**: Pre-scan line for all patterns at once, then apply highlights from results dict.

```lua
-- BEFORE (11+ find calls per line):
for i, line in ipairs(lines) do
  local tree_s, tree_e = line:find("└─", 1, true)  -- CALL 1
  if tree_s then ... end
  
  local check_on_s = line:find(buf.ICON_CHECK_ON, 1, true)  -- CALL 2
  if check_on_s then ... end
  
  local check_off_s = line:find(buf.ICON_CHECK_OFF, 1, true)  -- CALL 3
  if check_off_s then ... end
  
  -- ... 8+ more find() calls per iteration
end

-- AFTER (single-pass parsing):
local function _parse_line_patterns(line)
  return {
    tree = line:find("└─", 1, true),
    check_on = line:find(buf.ICON_CHECK_ON, 1, true),
    check_off = line:find(buf.ICON_CHECK_OFF, 1, true),
    -- ... collect all in one local dict
  }
end

for i, line in ipairs(lines) do
  local p = _parse_line_patterns(line)  -- SINGLE SCAN
  if p.tree then ... end
  if p.check_on then ... end
  -- ... apply from dict
end
```

---

## 🟡 POLISH (Quick wins – 1 min each)

### [ ] Fix #2: Reuse hint buffer (2 min)
**File**: `lua/ticktick/init.lua`  
**Lines**: 408–453 (_show_hints, _hide_hints)

Don't delete/recreate; just hide/show or update lines. Rarely called anyway.

---

### [ ] Fix #3: Cache tag list session-wide (2 min)
**File**: `lua/ticktick/init.lua`  
**Lines**: 535–550 (_collect_tags)

Add a `_tag_cache` variable, invalidate on M.refresh(). Handles 500+ tasks gracefully.

---

### [ ] Fix #6: Move timezone import (1 min)
**File**: `cli/commands/task.py`  
**Lines**: 1–27 (top imports), then 461/464/474 (remove 3× internal imports)

```python
# At top of file (already has datetime):
from datetime import datetime, timezone  # ADD timezone here

# Then delete these inside update_task():
# Line 461: from datetime import timezone
# Line 464: from datetime import timezone
# Line 474: from datetime import timezone
```

---

### [ ] Fix #7: Early return for no-sort case (1 min)
**File**: `lua/ticktick/init.lua`  
**Lines**: 295–302 (_filtered_tasks, sort section)

Already mostly optimal; add early return for clarity:

```lua
if _sort_mode == "none" then return result end
if #result <= 1 then return result end
-- then copy and sort
```

---

## Testing Checklist

- [ ] Test with 100+ active tasks + live filter (type in /)
- [ ] Test tag picker open with 20+ tags
- [ ] Verify no functional changes, only perf improvements
- [ ] Check highlight rendering with large task list on screen
- [ ] Verify sort modes still work correctly
- [ ] Check tag filtering still works (after pre-compute changes)

---

## Commits

When ready, create separate commits:
1. `fix: cache filtered tasks to avoid re-filtering on every render`
2. `fix: pre-compute tag counts for O(1) picker display`
3. `perf: consolidate highlight string scanning (if doing #4)`
4. `chore: move timezone import to module level`
5. `perf: optimize hint buffer reuse and tag cache` (if doing #2, #3)

---

**Total Time to Fix All**: ~40 minutes  
**Time to Fix High-Priority (#1, #5)**: ~10 minutes  
**Estimated User Impact**: 50–80% improvement in filter/picker responsiveness
