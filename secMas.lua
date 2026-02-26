-- secMas.lua
-- TSnake41/raylib-lua
require"timers"
local BakeSector -- Forward declaration
local map = { vertices = {}, lines = {}, sectors = {}, things = {} }
local selectedVertexIdx = nil
local secVerts = {}
local freeVert = false
local selectedThing = nil
_G.highlighted = nil
local siteCol = rl.new("Color", 255, 128, 64, 255)
local hSec = nil
local hover = nil
local snapX, snapZ = 0,0
local mapPath = 'map.lua'
local mousePos = {x = 0,y = 0}
local sectorIDS = {}
-- Create a directory for our temporary meshes
os.execute("mkdir -p temp_models")

-- --- FILE UTILS ---
function snap(value, increment)
  if increment == 0 then return value end
  return math.floor(value / increment + 0.5) * increment
end
function GetSnappedVertex(mouseX, mouseZ, threshold)
  local closestDist = threshold
  local snapX, snapZ = mouseX, mouseZ
  local found = false

  -- Iterate through the vertex pool
  for i, v in ipairs(map.vertices) do
    local dx = mouseX - v.x
    local dz = mouseZ - v.z
    local dist = math.sqrt(dx*dx + dz*dz)

    if dist < closestDist then
      closestDist = dist
      snapX = v.x
      snapZ = v.z
      found = true
    end
  end

  return snapX, snapZ, found
end
function GetLineIntersection(p1, p2, p3, p4)
  local dx1, dz1 = p2.x - p1.x, p2.z - p1.z
  local dx2, dz2 = p4.x - p3.x, p4.z - p3.z
  local det = (-dx2 * dz1 + dx1 * dz2)
  if math.abs(det) < 0.0001 then return nil end

  local s = (-dz1 * (p1.x - p3.x) + dx1 * (p1.z - p3.z)) / det
  local t = ( dx2 * (p1.z - p3.z) - dz2 * (p1.x - p3.x)) / det

  if s >= 0 and s <= 1 and t >= 0 and t <= 1 then
    return { x = p1.x + (t * dx1), z = p1.z + (t * dz1) }
  end
  return nil
end
local function WriteObjFile(filename, vTab, uTab, nTab)
  local file = io.open(filename, "w")
  if not file then return false end

  file:write("# Sector Mesh\n")
  for i = 1, #vTab, 3 do
    file:write(string.format("v %f %f %f\n", vTab[i], vTab[i+1], vTab[i+2]))
  end
  for i = 1, #uTab, 2 do
    file:write(string.format("vt %f %f\n", uTab[i], uTab[i+1]))
  end
  for i = 1, #nTab, 3 do
    file:write(string.format("vn %f %f %f\n", nTab[i], nTab[i+1], nTab[i+2]))
  end

  local count = #vTab / 3
  for i = 1, count, 3 do
    -- Format: v/vt/vn
    file:write(string.format("f %d/%d/%d %d/%d/%d %d/%d/%d\n",
      i, i, i, i+1, i+1, i+1, i+2, i+2, i+2))
  end
  file:close()
  return true
end
function CleanupOrphanedVertices()
  local usedIndices = {}
  local newVertices = {}
  local oldToNew = {}

  -- 1. Check which vertices are actually used by lines
  for _, l in ipairs(map.lines) do
    usedIndices[l.v1] = true
    usedIndices[l.v2] = true
  end

  -- 2. Build the new vertex list and a translation map
  for i, v in ipairs(map.vertices) do
    if usedIndices[i] then
      table.insert(newVertices, v)
      oldToNew[i] = #newVertices
    end
  end

  -- 3. Update all lines to use the new indices
  for _, l in ipairs(map.lines) do
    l.v1 = oldToNew[l.v1]
    l.v2 = oldToNew[l.v2]
  end

  -- 4. Replace the global vertex table
  map.vertices = newVertices
  print("Cleaned up orphans. New vertex count: " .. #map.vertices)
end
-- --- UTILS & INIT ---
local function ClearAll()
  if not map then return end

  if map.sectors then
    for _, s in ipairs(map.sectors) do
      -- We only need to unload the Model.
      -- Raylib handles the internal mesh unloading automatically.
      if s.fModel then rl.UnloadModel(s.fModel) end
      if s.cModel then rl.UnloadModel(s.cModel) end
    end
  end

  if map.vertices then for k in pairs(map.vertices) do map.vertices[k] = nil end end
  if map.lines then for k in pairs(map.lines) do map.lines[k] = nil end end
  if map.sectors then for k in pairs(map.sectors) do map.sectors[k] = nil end end
  if map.things then for k in pairs(map.things) do map.things[k] = nil end end

  selectedVertexIdx = nil
  _G.highlighted = nil
  hSec = nil
  collectgarbage("collect")
  print("Map cleared and VRAM flushed safely.")
end

local function GetImagesFolder()
  local textures = {}
  local handle = io.popen("ls images/*.png 2>/dev/null")
  if handle then
    for line in handle:lines() do
      local name = line:match("images/(.*)%.png")
      if name then textures[name] = line end
    end
    handle:close()
  end
  return textures
end
function WeldMapVertices(mapData, epsilon)
  epsilon = epsilon or 0.1 -- Any points closer than this are "the same"

  local vertices = mapData.vertices
  local remap = {}

  for i = 1, #vertices do
    if not remap[i] then
      remap[i] = i -- Default to itself
      for j = i + 1, #vertices do
        local dx = vertices[i].x - vertices[j].x
        local dz = vertices[i].z - vertices[j].z
        local distSq = dx*dx + dz*dz

        if distSq < (epsilon * epsilon) then
          -- J is close enough to I, weld J to I
          remap[j] = i
        end
      end
    end
  end

  -- Update lines to use the welded IDs
  for _, line in ipairs(mapData.lines) do
    line.v1 = remap[line.v1]
    line.v2 = remap[line.v2]
  end
end
function HealMapTable(mapData, gridSize)
  gridSize = gridSize or 1
  local seen = {} -- To track unique coordinate strings
  local remap = {} -- To map old vertex indices to new ones

  -- 1. Snap and find duplicates
  for i, v in ipairs(mapData.vertices) do
    v.x = math.floor(v.x / gridSize + 0.5) * gridSize
    v.z = math.floor(v.z / gridSize + 0.5) * gridSize

    local key = v.x .. "," .. v.z
    if not seen[key] then
      seen[key] = i
      remap[i] = i
    else
      -- Vertex already exists at this snapped location!
      remap[i] = seen[key]
    end
  end

  -- 2. Update all lines to use the "merged" vertex IDs
  for _, line in ipairs(mapData.lines) do
    line.v1 = remap[line.v1]
    line.v2 = remap[line.v2]
  end

  -- 3. Cleanup unused vertices (Optional but recommended)
  -- This part is optional, but it keeps your file small.
  print("Map Healed and Snapped to " .. gridSize)
end
function DragThing(idx)
  if not map.things[idx] then return end
  map.things[idx].x = worldMouse.x
  map.things[idx].z = worldMouse.y
  -- map.things[idx].x = snapX
  -- map.things[idx].z = snapZ
end
local isPickerOpen = false -- Safety gate to prevent double-triggering

function KindPicker(currentKind)
  -- 1. Prevent the function from running if it's already active
  if isPickerOpen then return nil end
  isPickerOpen = true

  local kindsFile = "kinds.kinds"
  local f = io.open(kindsFile, "r")
  if not f then
    isPickerOpen = false
    return nil
  end

  -- 2. Read the kinds from the file
  local kinds = {}
  for line in f:lines() do
    local kind = line:gsub("%s+$", "")
    if kind ~= "" then
      table.insert(kinds, kind)
    end
  end
  f:close()

  -- 3. Construct the YAD command
  -- We use a standard button grid (no --form) for instant closing on click
  local cmd = 'yad --title="Select Kind" --width=400 --center --on-top --text="Select a Thing Kind:" '

  for i, k in ipairs(kinds) do
    -- Use [brackets] for highlight to avoid GTK markup errors
    local label = (k == currentKind) and ("[" .. k .. "]") or k
    -- Assign exit codes starting at 11
    cmd = cmd .. string.format('--button="%s:%d" ', label, i + 10)
  end

  -- Add a standard Cancel button
  cmd = cmd .. '--button="Cancel:1"'

  -- 4. Execute and capture the exit code via the shell
  -- We append '; echo $?' so the shell prints the exit code of YAD
  local handle = io.popen(cmd .. ' 2>/dev/null; echo $?')
  local output = handle:read("*a")
  handle:close()

  -- 5. Clean up Raylib's input buffer
  -- This "forgets" any keys or clicks that happened while YAD had focus
  rl.PollInputEvents()

  -- 6. Parse the exit code from the shell output
  -- We look for the last number in the output string
  local finalCode = tonumber(output:match("%d+%s*$")) or 0

  local result = nil
  if finalCode >= 11 then
    local index = finalCode - 10
    result = kinds[index]
  end

  -- 7. Release the gate and return the selected kind
  isPickerOpen = false
  return result
end
function MakeThing(kind)
  local mp = worldMouse
  local icon = 55
  if kind=='p1start' then icon=55 end
  if kind=='p2start' then icon=56 end
  if kind=='monster' then icon=3 end
  if kind=='shooter' then icon=58 end

  local newThing = {
    x = mp.x,
    y = 0,
    z = mp.y,
    id = tostring(os.time()),
    kind = kind,
    icon = icon,
    rotation = 0,
    script = 'none'
  }
  table.insert(map.things,newThing)
end

function Lift(secID, fAmt, cAmt)
  local s = map.sectors[secID]
  if not s then return end
  s.fH = s.fH + (fAmt or 0)
  s.cH = s.cH + (cAmt or 0)
  BakeSector(secID)
  local neighborsToRebake = {}
  for _, l in ipairs(map.lines) do
    if l.s1 == secID and l.s2 and l.s2 > 0 then
      neighborsToRebake[l.s2] = true
    elseif l.s2 == secID and l.s1 > 0 then
      neighborsToRebake[l.s1] = true
    end
  end
  for nID, _ in pairs(neighborsToRebake) do
    BakeSector(nID)
  end
end
function Set(secID, fAmt, cAmt)
  local s = map.sectors[secID]
  if not s then return end
  s.fH = fAmt
  s.cH = cAmt
  BakeSector(secID)
  local neighborsToRebake = {}
  for _, l in ipairs(map.lines) do
    if l.s1 == secID and l.s2 and l.s2 > 0 then
      neighborsToRebake[l.s2] = true
    elseif l.s2 == secID and l.s1 > 0 then
      neighborsToRebake[l.s1] = true
    end
  end
  for nID, _ in pairs(neighborsToRebake) do
    BakeSector(nID)
  end
end
local backgroundColor = { 30, 30, 35, 255 }
local editor = {
  textures = GetImagesFolder(),
  texList = {},
  texIdx = 35,
  view3D = false,
  loaded = {},
  screenW = 1366,
  screenH = 768,
  gridSize = 16
}

for name, _ in pairs(editor.textures) do table.insert(editor.texList, name) end
table.sort(editor.texList)
if #editor.texList == 0 then table.insert(editor.texList, "DEFAULT") end
local function GetTex(name)
  return editor.loaded[name] or editor.loaded[editor.texList[1]] or editor.loaded["DEFAULT"]
end
function DrawRectangleLinesDashed(x, y, width, height, dashLen, color)
  local function drawDashedLine(startPos, endPos)
    local dx = endPos.x - startPos.x
    local dy = endPos.y - startPos.y
    local distance = math.sqrt(dx*dx + dy*dy)
    local segments = distance / (dashLen * 2)

    local stepX = (dx / distance) * dashLen
    local stepY = (dy / distance) * dashLen

    for i = 0, math.floor(segments) do
      local x1 = startPos.x + (i * 2 * stepX)
      local y1 = startPos.y + (i * 2 * stepY)
      local x2 = x1 + stepX
      local y2 = y1 + stepY

      -- Ensure we don't draw past the end point
      if i == math.floor(segments) then
        local remX = endPos.x - x1
        local remY = endPos.y - y1
        if math.sqrt(remX*remX + remY*remY) > dashLen then
          rl.DrawLineV(rl.new("Vector2", x1, y1), rl.new("Vector2", x1 + stepX, y1 + stepY), color)
        else
          rl.DrawLineV(rl.new("Vector2", x1, y1), endPos, color)
        end
      else
        rl.DrawLineV(rl.new("Vector2", x1, y1), rl.new("Vector2", x2, y2), color)
      end
    end
  end
  local tl = {x = x, y = y}
  local tr = {x = x + width, y = y}
  local bl = {x = x, y = y + height}
  local br = {x = x + width, y = y + height}
  drawDashedLine(tl, tr) -- Top
  drawDashedLine(tr, br) -- Right
  drawDashedLine(br, bl) -- Bottom
  drawDashedLine(bl, tl) -- Left
end
function DrawThings()
  if not map.things then return end
  for i = #map.things, 1, -1 do
    local Tex = GetTex(editor.texList[map.things[i].icon])
    local shooterTex = GetTex(editor.texList[59])
    local carpetTex = GetTex(editor.texList[54])
    local panelTex = GetTex(editor.texList[56])
    local ID = map.things[i].id
    local tWidth = 48
    local tHeight = 48
    local x = map.things[i].x
    local y = map.things[i].z
    local rotMod = 0
    local kind = map.things[i].kind
    if kind == 'carpet' then
      local temp1, temp2 = ID:match("([^,]+),([^,]+)")
      tWidth = tonumber(temp2) or Tex.width
      tHeight = tonumber(temp2) or Tex.height
      --print(temp2)
    end

    if kind == 'panel' then
      local temp1, temp2 = ID:match("([^,]+),([^,]+)")
      tWidth = tonumber(temp2) or Tex.width
      tHeight = tonumber(temp2) or Tex.height
      --print(temp2)
    end
    if kind == 'cube' then
      local temp1, temp2 = ID:match("([^,]+),([^,]+)")
      tWidth = tonumber(temp2) or Tex.width
      tHeight = tonumber(temp2) or Tex.height
      --print(temp2)
    end
    if kind=='shooter'then
      rotMod=90
      local dname, dscript, mySize = ID:match("([^,]+),([^,]+),([^,]+)")
      tWidth = tonumber(mySize) or Tex.width
      tHeight = tonumber(mySize) or Tex.width
    end
    --DrawTexturePro(Texture2D texture, Rectangle source, Rectangle dest, Vector2 origin, float rotation, Color tint);
    --
    rl.DrawTexturePro(Tex, {0,0,Tex.width,Tex.height}, {x , y, tWidth, tHeight}, {tWidth/2,tHeight/2}, map.things[i].rotation +rotMod, rl.WHITE)
    if kind=='shooter'then
      rl.DrawTexturePro(shooterTex, {0,0,shooterTex.width,shooterTex.height}, {x , y, tWidth, tHeight}, {tWidth/2,tHeight/2}, map.things[i].rotation +rotMod, {255,255,255,128})
    end
    if kind=='carpet'then
      rl.DrawTexturePro(carpetTex, {0,0,carpetTex.width,carpetTex.height}, {x , y, tWidth, tHeight}, {tWidth/2,tHeight/2}, 0, {255,255,255,128})
    end
    if kind=='panel'then
      rl.DrawTexturePro(panelTex, {0,0,panelTex.width,panelTex.height}, {x , y, tWidth, tHeight}, {tWidth/2,tHeight/2}, 0, {255,255,255,128})
    end
    if selectedThing and selectedThing==i then
      rl.DrawRectangleLines(x-24, y-24, 48, 48, rl.ORANGE)
      if map.things[i].kind=='shooter' then
        local hit = GetThingFacingHit(map.things[i])
        if hit then
          rl.DrawLineV({x=map.things[i].x, y=map.things[i].z}, {x=hit.x, y=hit.z}, rl.RED)
          rl.DrawCircle(hit.x, hit.z, 4, rl.YELLOW)
        end
      end
      if kind=='zone' then
        --local input =  map.things[i].id
        local width, height = ID:match("([^,]+),([^,]+)")
        DrawRectangleLinesDashed(map.things[i].x-width/2, map.things[i].z-height/2, width, height, 1, rl.WHITE)
      end
    end

  end

end
rl.InitWindow(editor.screenW, editor.screenH, "Raylib-Lua Map Editor")
rl.SetTargetFPS(60)
rl.HideCursor()
for _, name in ipairs(editor.texList) do
  local path = editor.textures[name]
  if path then
    local t = rl.LoadTexture(path)
    rl.SetTextureFilter(t, rl.TEXTURE_FILTER_POINT)
    rl.SetTextureWrap(t, rl.TEXTURE_WRAP_REPEAT)
    editor.loaded[name] = t
  end
end

if not editor.loaded[editor.texList[1]] then
  local img = rl.GenImageChecked(64, 64, 32, 32, rl.MAGENTA, rl.BLACK)
  editor.loaded["DEFAULT"] = rl.LoadTextureFromImage(img)
  rl.UnloadImage(img)
end



local camera = rl.new("Camera3D")
camera.up = rl.new("Vector3", 0, 1, 0)
camera.fovy = 60.0
camera.projection = rl.CAMERA_PERSPECTIVE
local camPos = {x = 0, y = 15, z = 0}
local camRot = {x = 0, y = 0}
local cam2d = rl.new("Camera2D")
cam2d.target = rl.new("Vector2", 0, 0)
cam2d.offset = rl.new("Vector2", 0, 0)
cam2d.rotation = 0.0
cam2d.zoom = 1.0
local function SaveMap(path)
  if path==nil then path = "map.lua" end
  local file = io.open(path, "w")

  if not file then return end
  file:write("return {\n    vertices = {\n")
  for i, v in ipairs(map.vertices) do
    file:write(string.format("        { x = %d, z = %d }, -- %d\n", v.x, v.z, i))
  end
  file:write("    },\n    sectors = {\n")
  for i, s in ipairs(map.sectors) do
    file:write(string.format("        [%d] = { light = %d, fH = %d, cH = %d, fTex = '%s', cTex = '%s' },\n",
      i, s.light or 255, s.fH or 0, s.cH or 64, s.fTex or "NONE", s.cTex or "NONE"))
  end
  file:write("    },\n    lines = {\n")
  local i = 1
  for _, l in ipairs(map.lines) do

    file:write(string.format("        { v1 = %d, v2 = %d, s1 = %d, s2 = %s, tex = '%s', texUpper = '%s', texLower = '%s' }, --%d\n",
      l.v1, l.v2, l.s1, l.s2 or "nil", l.tex or "WALL", l.texUpper or l.tex or "WALL", l.texLower or l.tex or "WALL",i))
    i = i + 1
  end
  file:write("    },\n    things = {\n")
  for _, l in ipairs(map.things) do
    file:write(string.format("        { x = %d, y = %d, z = %d, id = '%s', icon = %d , kind = '%s' , rotation = %d, script = '%s' },\n",
      l.x, l.y, l.z, l.id, l.icon ,l.kind, l.rotation ,l.script))
  end
  file:write("    }\n}")
  file:close()
  print("SAVED!")
end
function SaveMapDialog(currentPath)
  -- Start with the base command
  local cmd = 'yad --file --save --confirm-overwrite --title="Save Map As..." ' ..
    '--file-filter="Map files | *.lua" --width=800 --height=600 --center'

  -- If we have a path (e.g., "maps/level1.lua"), pre-fill the dialog
  if currentPath and currentPath ~= "" then
    cmd = cmd .. ' --filename="' .. currentPath .. '"'
  end

  local handle = io.popen(cmd)
  local result = handle:read("*a")
  handle:close()

  if result ~= "" then
    local path = result:gsub("%s+$", "")
    if not path:match("%.lua$") then
      path = path .. ".lua"
    end
    return path
  end
  return nil
end
function SortSectorLines(sectorId)
  local sectorLines = {}
  -- Extract lines for this sector
  for i = #map.lines, 1, -1 do
    if map.lines[i].s1 == sectorId then
      table.insert(sectorLines, table.remove(map.lines, i))
    end
  end

  if #sectorLines == 0 then return end

  local sorted = {}
  table.insert(sorted, table.remove(sectorLines, 1))

  -- Try to chain them together
  while #sectorLines > 0 do
    local lastV2 = sorted[#sorted].v2
    local found = false

    for i, l in ipairs(sectorLines) do
      if l.v1 == lastV2 then
        table.insert(sorted, table.remove(sectorLines, i))
        found = true
        break
      end
    end

    if not found then
      -- If we can't find a connection, the line might be reversed
      for i, l in ipairs(sectorLines) do
        if l.v2 == lastV2 then
          -- Flip the line
          local tmp = l.v1
          l.v1 = l.v2
          l.v2 = tmp
          table.insert(sorted, table.remove(sectorLines, i))
          found = true
          break
        end
      end
    end

    -- Safety break to prevent infinite loops on broken geo
    if not found then break end
  end

  -- Put them back into the main map
  for _, l in ipairs(sorted) do
    table.insert(map.lines, l)
  end

  -- Put any remaining (disconnected) lines back too
  for _, l in ipairs(sectorLines) do
    table.insert(map.lines, l)
  end
end
function ForceClockwise(sectorId)
  local sum = 0
  local sectorLines = {}

  -- Gather this sector's lines
  for _, l in ipairs(map.lines) do
    if l.s1 == sectorId then
      table.insert(sectorLines, l)
    end
  end

  -- Calculate Area (Shoelace Formula)
  for _, l in ipairs(sectorLines) do
    local v1 = map.vertices[l.v1]
    local v2 = map.vertices[l.v2]
    sum = sum + (v2.x - v1.x) * (v2.z + v1.z)
  end

  -- If sum is negative, it's Counter-Clockwise (depending on coordinate system)
  -- If your 3D view is still flipped, change < 0 to > 0
  if sum < 0 then
    print("Reversing winding for Sector " .. sectorId)
    for _, l in ipairs(sectorLines) do
      -- Flip vertex indices
      local temp = l.v1
      l.v1 = l.v2
      l.v2 = temp
    end
    -- After flipping all lines, we must re-sort them to keep the chain 1-2-3-4
    SortSectorLines(sectorId)
  end
end
local function CreateSectorModel(vTab, uTab)
  local mesh = rl.new("Mesh")
  mesh.vertexCount = #vTab / 3
  mesh.triangleCount = #vTab / 9
  local vData = rl.new("float[?]", #vTab)
  local uData = rl.new("float[?]", #uTab)
  for i=0, #vTab-1 do vData[i] = vTab[i+1] end
  for i=0, #uTab-1 do uData[i] = uTab[i+1] end
  mesh.vertices = vData
  mesh.texcoords = uData
  rl.UploadMesh(mesh, false)
  return rl.LoadModelFromMesh(mesh), vData, uData, mesh
end

-- Modified Safe Unload Logic
local function SafeUnloadMesh(mesh)
  if mesh ~= nil then
    -- Nullify the pointers so Raylib doesn't try to 'free()' LuaJIT memory
    mesh.vertices = nil
    mesh.texcoords = nil
    mesh.normals = nil
    mesh.colors = nil
    mesh.tangents = nil
    mesh.texcoords2 = nil
    mesh.indices = nil
    -- Now it only clears the VAO/VBO from the GPU (VRAM)
    rl.UnloadMesh(mesh)
  end
end
local function DeleteSector(id)
  if not id or not map.sectors[id] then return end
  Locked = true

  local s = map.sectors[id]

  -- 1. Unload from RAM/VRAM
  if s.fModel then rl.UnloadModel(s.fModel) end
  if s.cModel then rl.UnloadModel(s.cModel) end

  -- 2. Delete the physical files
  os.remove(string.format("temp_models/s%d_f.obj", id))
  os.remove(string.format("temp_models/s%d_c.obj", id))

  -- 3. Portal Sealing & Line Removal
  for i = #map.lines, 1, -1 do
    local l = map.lines[i]
    if l.s2 == id then l.s2 = nil end
    if l.s1 == id then table.remove(map.lines, i) end
  end

  table.remove(map.sectors, id)

  -- 4. Shift IDs and Rename Files
  -- Since we use filenames based on IDs, we must rename files of sectors that shifted
  for i = id, #map.sectors do
    local oldF = string.format("temp_models/s%d_f.obj", i+1)
    local newF = string.format("temp_models/s%d_f.obj", i)
    local oldC = string.format("temp_models/s%d_c.obj", i+1)
    local newC = string.format("temp_models/s%d_c.obj", i)
    os.rename(oldF, newF)
    os.rename(oldC, newC)
  end

  -- Update line references
  for _, l in ipairs(map.lines) do
    if l.s1 > id then l.s1 = l.s1 - 1 end
    if type(l.s2) == "number" and l.s2 > id then l.s2 = l.s2 - 1 end
  end

  Locked = false
  print("Sector " .. id .. " purged via File System.")
  --CleanupOrphanedVertices()
  CleanupMap()
end
function AutoStitchPortals()
  for i = 1, #map.lines do
    local l1 = map.lines[i]
    for j = i + 1, #map.lines do
      local l2 = map.lines[j]
      local sameVertices = (l1.v1 == l2.v1 and l1.v2 == l2.v2) or
        (l1.v1 == l2.v2 and l1.v2 == l2.v1)

      if sameVertices and l1.s1 ~= l2.s1 then
        -- Set BOTH properties to be safe
        l1.portalTo = l2.s1
        l1.s2 = l2.s1

        l2.portalTo = l1.s1
        l2.s2 = l1.s1
      end
    end
  end
end
local function LoadMap(path)
  ClearAll()
  local success, result = pcall(dofile, path)
  if success and result then
    map.vertices = result.vertices or {}
    map.lines = result.lines or {}
    map.sectors = result.sectors or {}
    map.things = result.things or {}
    for s_id, _ in pairs(map.sectors) do
      BakeSector(s_id)
      AutoStitchPortals()
    end
    print("LOADED & REBAKED SUCCESSFULLY!")
  else
    print("Load Error: " .. tostring(result))
  end
  collectgarbage("collect")
end
function OpenMapDialog()
  -- --file: Open in file-selection mode
  -- --title: Window title
  -- --file-filter: Only show map files
  local cmd = 'yad --file --title="Load Map File" --file-filter="Map files | *.lua " --width=800 --height=600 --center'
  local handle = io.popen(cmd)
  local result = handle:read("*a")
  handle:close()

  -- YAD returns the path with a newline, so we strip it
  if result ~= "" then
    return result:gsub("%s+$", "")
  end
  return nil
end
local function KnifeSector()
  if not knifeStart then
    -- First click: Set the start point
    knifeStart = { x = snapX, z = snapZ }
    print("Knife Start set at: ", snapX, snapZ)
  elseif knifeStart and not knifeEnd then
    -- Second click: Set the end point
    knifeEnd = { x = snapX, z = snapZ }
    print("Knife End set at: ", snapX, snapZ)
  else
    -- Third click: Reset and start a new knife line
    knifeStart = { x = snapX, z = snapZ }
    knifeEnd = nil
  end
end

local function FixSectors()
  -- 1. Order the lines 1, 2, 3, 4
  for sID, _ in pairs(map.sectors) do
    SortSectorLines(sID)
  end
  -- 2. Link portals between neighbors
  AutoStitchPortals()
  -- 3. Fix 'inside-out' walls and re-bake 3D
  for sID, _ in pairs(map.sectors) do
    ForceClockwise(sID)
    if BakeSector then BakeSector(sID) end
  end
end
local function KnifeCut()

  -- We must store the count because we will be adding sectors inside the loop
  local originalSectorCount = #map.sectors
  for sID = 1, originalSectorCount do
    local intersections = {}
    -- 1. Find all lines in this sector crossed by the knife
    for i, l in ipairs(map.lines) do
      if l.s1 == sID then
        local p1, p2 = map.vertices[l.v1], map.vertices[l.v2]
        local hit = GetLineIntersection(p1, p2, knifeStart, knifeEnd)
        if hit then
          table.insert(intersections, { lineIdx = i, pos = hit, lineRef = l })
        end
      end
    end
    -- 2. Handle "Corner Hits" (Deduplicate vertices that are the same)
    local uniqueHits = {}
    for _, hit in ipairs(intersections) do
      local isDup = false
      for _, u in ipairs(uniqueHits) do
        if math.abs(u.pos.x - hit.pos.x) < 0.1 and math.abs(u.pos.z - hit.pos.z) < 0.1 then
          isDup = true; break
        end
      end
      if not isDup then table.insert(uniqueHits, hit) end
    end
    -- 3. We only slice if the knife crosses the sector at exactly 2 points
    if #uniqueHits == 2 then
      -- Create the two new intersection vertices
      table.insert(map.vertices, { x = uniqueHits[1].pos.x, z = uniqueHits[1].pos.z })
      local nv1 = #map.vertices
      table.insert(map.vertices, { x = uniqueHits[2].pos.x, z = uniqueHits[2].pos.z })
      local nv2 = #map.vertices
      -- 4. Split existing lines at intersection points
      for _, hit in ipairs(intersections) do
        local oldV2 = hit.lineRef.v2
        -- Distance check to see which new vertex this line segment should hit
        local d1 = (hit.pos.x - map.vertices[nv1].x)^2 + (hit.pos.z - map.vertices[nv1].z)^2
        local targetNV = (d1 < 1.0) and nv1 or nv2
        -- Shorten the original line
        hit.lineRef.v2 = targetNV
        -- Create the new line for the second half
        table.insert(map.lines, {
          v1 = targetNV,
          v2 = oldV2,
          s1 = sID,
          tex = hit.lineRef.tex,
          portalTo = hit.lineRef.portalTo
        })
      end
      -- 5. Create the New Sector (copy parent data)
      local parent = map.sectors[sID]
      table.insert(map.sectors, {
        fH = parent.fH, cH = parent.cH,
        fTex = parent.fTex, cTex = parent.cTex,
        light = parent.light or 255
      })
      local newSID = #map.sectors
      -- 6. Create the internal "Knife Cut" Portal (Two unique lines)
      -- One line for Original Sector (nv1 -> nv2)
      table.insert(map.lines, { v1 = nv1, v2 = nv2, s1 = sID, portalTo = newSID, tex = parent.fTex })
      -- One line for New Sector (nv2 -> nv1) - This maintains winding order
      table.insert(map.lines, { v1 = nv2, v2 = nv1, s1 = newSID, portalTo = sID, tex = parent.fTex })
      -- 7. Migration Logic: Move lines to the "new" side of the knife
      local function GetSide(p)
        return (knifeEnd.x - knifeStart.x) * (p.z - knifeStart.z) - (knifeEnd.z - knifeStart.z) * (p.x - knifeStart.x)
      end
      for _, l in ipairs(map.lines) do
        -- Only look at lines currently assigned to the sector we are splitting
        if l.s1 == sID then
          -- Don't migrate the new portal line we just gave to sID
          if not (l.v1 == nv1 and l.v2 == nv2 and l.portalTo == newSID) then
            local mv1, mv2 = map.vertices[l.v1], map.vertices[l.v2]
            local midX, midZ = (mv1.x + mv2.x)/2, (mv1.z + mv2.z)/2
            -- If the midpoint of the wall is on the positive side of the knife
            if GetSide({x = midX, z = midZ}) > 0 then
              l.s1 = newSID
              -- IMPORTANT: Update the 'backside' of this wall if it was a portal
              -- This ensures the neighbor knows its new neighbor is newSID
              if l.portalTo then
                for _, neighborLine in ipairs(map.lines) do
                  if neighborLine.s1 == l.portalTo and neighborLine.portalTo == sID then
                    neighborLine.portalTo = newSID
                  end
                end
              end
            end
          end
        end
      end
      -- Re-calculate geometry for both sectors
      if BakeSector then
        BakeSector(sID)
        BakeSector(newSID)
      end
    end
  end
  -- Clear knife selection
  knifeStart, knifeEnd = nil, nil
  print("Slicing Complete.")
  CleanupMap()
  BakeSector()
  AutoStitchPortals()
  FixSectors()


end

local function SelectThingAtMouse()
  local mp = worldMouse
  local grabRadius = 20 -- How many pixels away the mouse can be

  selectedThing = nil -- Clear previous selection

  for i, t in ipairs(map.things) do
    -- Calculate distance between mouse and thing (2D space)
    local dx = mp.x - t.x
    local dz = mp.y - t.z -- Remember: your things use .z for 2D 'y'
    local dist = math.sqrt(dx*dx + dz*dz)

    if dist < grabRadius then
      selectedThing = i
      ---print("Selected Thing: " .. t.id)
      return
    end
  end
end
local function IsPointInSector(x, z, s_id)
  local inside = false
  if not map.sectors[s_id] then return false end
  for _, l in ipairs(map.lines) do
    if l.s1 == s_id then
      local v1, v2 = map.vertices[l.v1], map.vertices[l.v2]
      if v1 and v2 then
        if ((v1.z > z) ~= (v2.z > z)) and
          (x < (v2.x - v1.x) * (z - v1.z) / (v2.z - v1.z) + v1.x) then
          inside = not inside
        end
      end
    end
  end
  return inside
end

local function GetSectorAt(px, pz)
  for s_id, _ in pairs(map.sectors) do
    if IsPointInSector(px, pz, s_id) then return s_id end
  end
  return nil
end


local function GetSectorWinding(s_id)
  local area = 0
  -- Ensure we are iterating the table, not the ID
  for _, l in ipairs(map.lines) do
    if l.s1 == s_id then
      local v1 = map.vertices[l.v1]
      local v2 = map.vertices[l.v2]
      if v1 and v2 then
        -- Signed Area formula
        area = area + (v1.x * v2.z) - (v2.x * v1.z)
      end
    end
  end
  -- If area > 0, it's Clockwise. If < 0, Counter-Clockwise.
  return area > 0
end
function CleanupMap()
  print("Starting Map Sanitization...")
  local uniqueVertices = {}
  local vertexMap = {} -- Maps old index to new index
  local newVertices = {}

  -- 1. Identify and Merge Duplicate Vertices
  for i, v in ipairs(map.vertices) do
    local found = false
    for j, uv in ipairs(uniqueVertices) do
      -- If vertex is within 0.1 units, consider it a duplicate
      if math.abs(v.x - uv.x) < 0.1 and math.abs(v.z - uv.z) < 0.1 then
        vertexMap[i] = j
        found = true
        break
      end
    end
    if not found then
      table.insert(newVertices, v)
      table.insert(uniqueVertices, v)
      vertexMap[i] = #newVertices
    end
  end
  map.vertices = newVertices

  -- 2. Update all lines to use the new vertex indices
  for i = #map.lines, 1, -1 do
    local l = map.lines[i]
    l.v1 = vertexMap[l.v1]
    l.v2 = vertexMap[l.v2]

    -- 3. Remove "Zero-Length" Lines (v1 == v2)
    -- These usually happen if a knife cut was too close to a corner
    if l.v1 == l.v2 then
      table.remove(map.lines, i)
    end
  end

  -- 4. Final Portal Sync
  -- Ensure every portalTo has a matching line coming back
  for _, l1 in ipairs(map.lines) do
    if l1.portalTo then
      local foundMatch = false
      for _, l2 in ipairs(map.lines) do
        if l2.s1 == l1.portalTo and l2.portalTo == l1.s1 then
          -- Check if they share the same vertices (reversed)
          if (l1.v1 == l2.v2 and l1.v2 == l2.v1) then
            foundMatch = true
            break
          end
        end
      end

      if not foundMatch then
        -- This portal is "broken" (one-way).
        -- We turn it back into a normal wall so the sector is selectable again.
        print("Fixed broken portal in Sector " .. l1.s1)
        l1.portalTo = nil
      end
    end
  end

  -- Re-bake everything to apply changes to the 3D world
  for sID, _ in pairs(map.sectors) do
    BakeSector(sID)
  end
  print("Cleanup Complete. Vertices reduced to: " .. #map.vertices)
end

function GetWorldMouse()
  return {
    x = rl.GetMouseX(),
    y = rl.GetMouseY()
  }
end

function DrawSector2D(sectorId)
  if not map.sectors[sectorId] then return end
  local highlightColor = rl.LIME
  --cam2d.zoom
  local thickness = 5 - cam2d.zoom
  local vNum = 1
  for _, l in ipairs(map.lines) do
    if l.s1 == sectorId then
      local v1 = map.vertices[l.v1]
      local v2 = map.vertices[l.v2]
      local p1 = { x = v1.x , y = v1.z  , vNum = vNum }
      local p2 = { x = v2.x , y = v2.z  , vNum = vNum}
      table.insert(secVerts,p1)
      -- Draw the main line
      rl.DrawLineEx(
        {p1.x, p1.y},
        {p2.x, p2.y},
        thickness,
        highlightColor
      )

      if l.portalTo then
        local mid = { x = (p1.x + p2.x)/2, y = (p1.y + p2.y)/2 }
        rl.DrawText("P", mid.x, mid.y, 16, rl.YELLOW)
      end
      vNum = vNum + 1
    end
  end
  for _, v in ipairs(secVerts) do
    rl.DrawRectangle(v.x-11, v.y-11, 22, 22, rl.BLACK);
    rl.DrawText(tostring(v.vNum), v.x-6, v.y-6, 12, rl.YELLOW)
  end
  secVerts = {}
end
function DrawSelectedSector2D(sectorId)
  if not map.sectors[sectorId] then return end
  local highlightColor = rl.BLUE
  --cam2d.zoom
  local thickness = 5 - cam2d.zoom
  local vNum = 1
  for _, l in ipairs(map.lines) do
    if l.s1 == sectorId then
      local v1 = map.vertices[l.v1]
      local v2 = map.vertices[l.v2]
      local p1 = { x = v1.x , y = v1.z  , vNum = vNum }
      local p2 = { x = v2.x , y = v2.z  , vNum = vNum}
      table.insert(secVerts,p1)
      -- Draw the main line
      rl.DrawLineEx(
        {p1.x, p1.y},
        {p2.x, p2.y},
        thickness,
        highlightColor
      )
      vNum = vNum + 1
    end
  end
  secVerts = {}
end
function LinuxScriptPrompt(title, message, default)
  local scriptDir = "scripts/"
  local helpText = ""

  -- 1. Scan the scripts folder and extract the first lines
  local pfile = io.popen("ls " .. scriptDir .. "*.lua 2>/dev/null")
  if pfile then
    for filename in pfile:lines() do
      local scriptName = filename:match("([^/]+)%.lua")
      local f = io.open(filename, "r")
      if f then
        local firstLine = f:read("*l") or ""
        -- Clean up the "--" comment markers
        firstLine = firstLine:gsub("^%-%-", ""):gsub("^%s+", "")
        helpText = helpText .. string.format("%s: %s\n", scriptName:upper(), firstLine)
        f:close()
      end
    end
    pfile:close()
  end

  -- 2. Build and run the YAD command
  -- @ prefix in field 1 (TXT) allows multiline strings
  local cmd = string.format(
    'yad --form --title="%s" --text="%s" ' ..
    '--field=":TXT" "%s" ' ..
    '--field="Script Command:ENTRY" "%s" ' ..
    '--width=600 --height=500 --center --button="OK:0" --button="Cancel:1"',
    title, message, "@" .. helpText, default or ""
  )

  local handle = io.popen(cmd)
  local result = handle:read("*a")
  handle:close()

  -- 3. Parse the result (separated by |)
  if result and result ~= "" then
    local parts = {}
    for part in result:gmatch("[^|]+") do
      table.insert(parts, part)
    end

    -- The second field (parts[2]) is our ENTRY field
    local finalOutput = (parts[2] or ""):gsub("%s+$", "")
    return finalOutput
  end

  return ""
end
function LinuxPrompt(title, message, default)
  local cmd = string.format('zenity --entry --title="%s" --text="%s" --entry-text="%s"',
    title, message, default or "")
  local handle = io.popen(cmd)
  local result = handle:read("*a"):gsub("\n", "")
  handle:close()
  return result
end
function TestGame()
  os.execute('raylua_s /root/myGame/main.lua')
end
function GetThingFacingHit(thing)
  local angle = (thing.rotation or 0) * (math.pi / 180) -- Convert degrees to radians
  local rayLength = 2000 -- How far the "targeting" reaches

  -- The end point of our "virtual" ray
  local rayEnd = {
    x = thing.x + math.cos(angle) * rayLength,
    z = thing.z + math.sin(angle) * rayLength
  }

  local closestDist = rayLength
  local hitPoint = nil

  -- Loop through all lines to find the closest wall hit
  for _, line in ipairs(map.lines) do
    local v1 = map.vertices[line.v1]
    local v2 = map.vertices[line.v2]

    -- Check intersection between the wall and our ray
    local hit = GetLineIntersection(
      {x = thing.x, z = thing.z}, rayEnd, -- Our Ray
      v1, v2                              -- The Wall
    )

    if hit then
      -- Calculate distance to find the NEAREST wall
      local dx = hit.x - thing.x
      local dz = hit.z - thing.z
      local dist = math.sqrt(dx*dx + dz*dz)

      if dist < closestDist then
        closestDist = dist
        hitPoint = hit
      end
    end
  end

  return hitPoint
end
function ShootDecal()
  local hit = GetThingFacingHit(selectedThing)

  if hit then
    -- 1. Get the wall angle in radians
    local wallRad = hit.wallAngle * (math.pi / 180)

    -- 2. Calculate the "Push" direction (90 degrees from the wall)
    -- We use -90 or +90 depending on which side of the line you are on.
    -- Usually, adding 90 degrees pushes the decal "out" toward the player.
    local pushRad = wallRad + (math.pi / 2)

    -- 3. Apply the 0.1 offset
    local finalX = hit.x + math.cos(pushRad) * 0.1
    local finalZ = hit.z + math.sin(pushRad) * 0.1

    -- 4. Spawn the decal/switch
    table.insert(map.things, {
      x = finalX,
      z = finalZ,
      y = 32,
      angle = hit.wallAngle, -- Makes the sprite lie flat against the wall
      tex = "switch_off"
    })
  end


end
function BakeSector(existing_id)
  local targetID = existing_id or (#map.sectors + 1)
  local sectorLines = {}
  -- Identify lines and FORCE them to the current texture
  local currentTex = editor.texList[editor.texIdx]
  for _, l in ipairs(map.lines) do
    if l.s1 == (existing_id or 0) then
      if not existing_id then
        l.s1 = targetID
        l.tex = currentTex
      end
      table.insert(sectorLines, l)
    end
  end
  for _, l in ipairs(map.lines) do
    if l.s1 == (existing_id or 0) then
      if not existing_id then l.s1 = targetID end
      table.insert(sectorLines, l)
    end
  end

  if #sectorLines >= 3 then
    local fH = (existing_id and map.sectors[existing_id] and map.sectors[existing_id].fH) or 0
    local cH = (existing_id and map.sectors[existing_id] and map.sectors[existing_id].cH) or 64
    local isClockwise = GetSectorWinding(targetID)
    local fVerts, cVerts, fUvs, cUvs, fNorms, cNorms = {}, {}, {}, {}, {}, {}
    local root = map.vertices[sectorLines[1].v1]
    for i = 1, #sectorLines do
      local vB = map.vertices[sectorLines[i].v1]
      local vC = map.vertices[sectorLines[i].v2]
      if vB and vC then
        -- Define local vertex order based on winding
        -- We want Floor to always face UP, Ceiling to always face DOWN
        local first = isClockwise and vC or vB
        local second = isClockwise and vB or vC
        -- FLOOR (Standardized to face UP)
        table.insert(fVerts, root.x); table.insert(fVerts, fH); table.insert(fVerts, root.z)
        table.insert(fVerts, first.x); table.insert(fVerts, fH); table.insert(fVerts, first.z)
        table.insert(fVerts, second.x); table.insert(fVerts, fH); table.insert(fVerts, second.z)
        for j=1,3 do table.insert(fNorms, 0); table.insert(fNorms, 1); table.insert(fNorms, 0) end
        table.insert(fUvs, root.x/64); table.insert(fUvs, root.z/64)
        table.insert(fUvs, first.x/64); table.insert(fUvs, first.z/64)
        table.insert(fUvs, second.x/64); table.insert(fUvs, second.z/64)
        -- CEILING (Standardized to face DOWN)
        table.insert(cVerts, root.x); table.insert(cVerts, cH); table.insert(cVerts, root.z)
        table.insert(cVerts, second.x); table.insert(cVerts, cH); table.insert(cVerts, second.z)
        table.insert(cVerts, first.x); table.insert(cVerts, cH); table.insert(cVerts, first.z)
        for j=1,3 do table.insert(cNorms, 0); table.insert(cNorms, -1); table.insert(cNorms, 0) end
        table.insert(cUvs, root.x/64); table.insert(cUvs, root.z/64)
        table.insert(cUvs, second.x/64); table.insert(cUvs, second.z/64)
        table.insert(cUvs, first.x/64); table.insert(cUvs, first.z/64)
      end
    end
    if existing_id and map.sectors[existing_id] then
      if map.sectors[existing_id].fModel then rl.UnloadModel(map.sectors[existing_id].fModel) end
      if map.sectors[existing_id].cModel then rl.UnloadModel(map.sectors[existing_id].cModel) end
    end
    local fP = string.format("temp_models/s%d_f.obj", targetID)
    local cP = string.format("temp_models/s%d_c.obj", targetID)
    WriteObjFile(fP, fVerts, fUvs, fNorms)
    WriteObjFile(cP, cVerts, cUvs, cNorms)
    local sData = {
      fH = fH, cH = cH,
      -- Check if there's an existing light value, otherwise default to 255
      light = (existing_id and map.sectors[existing_id] and map.sectors[existing_id].light) or 255,
      fModel = rl.LoadModel(fP),
      cModel = rl.LoadModel(cP),
      fTex = (existing_id and map.sectors[existing_id] and map.sectors[existing_id].fTex) or editor.texList[editor.texIdx],
      cTex = (existing_id and map.sectors[existing_id] and map.sectors[existing_id].cTex) or editor.texList[editor.texIdx]
    }

    sData.fModel.materials[0].maps[rl.MATERIAL_MAP_DIFFUSE].texture = GetTex(sData.fTex)
    sData.cModel.materials[0].maps[rl.MATERIAL_MAP_DIFFUSE].texture = GetTex(sData.cTex)
    if existing_id then map.sectors[existing_id] = sData else table.insert(map.sectors, sData) end
    if not existing_id then selectedVertexIdx = nil end
  end
end

local function LookAt()
  if not map.sectors or #map.sectors == 0 then return nil end
  local ray = rl.GetScreenToWorldRay(rl.new("Vector2", editor.screenW/2, editor.screenH/2), camera)
  local bestDist = 5000.0
  local hitInfo = nil
  for i, l in ipairs(map.lines) do
    local s1 = map.sectors[l.s1]
    local s2 = (l.s2 and l.s2 > 0) and map.sectors[l.s2] or nil
    local v1, v2 = map.vertices[l.v1], map.vertices[l.v2]
    if v1 and v2 and s1 then
      local function CheckQuad(bot, top, part)
        if top <= bot then return end
        local p1 = rl.new("Vector3", v1.x, bot, v1.z)
        local p2 = rl.new("Vector3", v2.x, bot, v2.z)
        local p3 = rl.new("Vector3", v2.x, top, v2.z)
        local p4 = rl.new("Vector3", v1.x, top, v1.z)
        local hit = rl.GetRayCollisionQuad(ray, p1, p2, p3, p4)
        if not hit.hit then hit = rl.GetRayCollisionQuad(ray, p4, p3, p2, p1) end
        if hit.hit and hit.distance < bestDist then
          bestDist = hit.distance
          hitInfo = { type = "wall", id = i, part = part, sector = l.s1 }
        end
      end
      if not s2 then CheckQuad(s1.fH, s1.cH, "mid")
      else
        local cMin, cMax = math.min(s1.cH, s2.cH), math.max(s1.cH, s2.cH)
        if cMax > cMin then CheckQuad(cMin, cMax, "upper") end
        local fMin, fMax = math.min(s1.fH, s2.fH), math.max(s1.fH, s2.fH)
        if fMax > fMin then CheckQuad(fMin, fMax, "lower") end
      end
    end
  end
  for i, s in ipairs(map.sectors) do
    for _, p in ipairs({{h = s.fH, type = "floor"}, {h = s.cH, type = "ceiling"}}) do
      local hit = rl.GetRayCollisionQuad(ray,
        rl.new("Vector3", -5000, p.h, -5000), rl.new("Vector3", -5000, p.h, 5000),
        rl.new("Vector3", 5000, p.h, 5000), rl.new("Vector3", 5000, p.h, -5000))
      if hit.hit and hit.distance < bestDist then
        if IsPointInSector(hit.point.x, hit.point.z, i) then
          bestDist = hit.distance
          hitInfo = { type = p.type, sector = i }
        end
      end
    end
  end
  return hitInfo
end

local function DrawWalls(activeHit)
  rl.rlSetTexture(0)
  local p = (math.sin(rl.GetTime() * 10) + 1) / 2
  local hCol = { 255, math.floor(255 - (p * 255)), math.floor(255 - (p * 255)), 255 }
  for lineIdx, l in ipairs(map.lines) do
    local v1_orig, v2_orig = map.vertices[l.v1], map.vertices[l.v2]
    local s1 = map.sectors[l.s1]
    if v1_orig and v2_orig and s1 then
      -- Determine if we need to flip this wall's winding
      local isCW = GetSectorWinding(l.s1)
      local vStart = isCW and v1_orig or v2_orig
      local vEnd   = isCW and v2_orig or v1_orig
      local dist = math.sqrt((vEnd.x-vStart.x)^2 + (vEnd.z-vStart.z)^2) / 64
      local function DrawSegment(bot, top, texName, partName)
        if top <= bot then return end
        local tObj = GetTex(texName)
        local h_tile = (top - bot) / 64
        local brite = s1.light or 255
        local r, g, b, a = brite, brite, brite, 255
        if _G.highlighted and _G.highlighted.id == lineIdx and _G.highlighted.part == partName then
          r, g, b, a = unpack(hCol)
          if rl.IsKeyDown(rl.KEY_B) then r, g, b, a = brite, brite, brite, 255 end
        end
        rl.rlSetTexture(tObj.id)
        rl.rlBegin(rl.RL_QUADS)
        rl.rlColor4ub(r, g, b, a)
        -- Textures now flow correctly based on the flipped winding
        rl.rlTexCoord2f(0, h_tile);    rl.rlVertex3f(vStart.x, bot, vStart.z)
        rl.rlTexCoord2f(dist, h_tile); rl.rlVertex3f(vEnd.x, bot, vEnd.z)
        rl.rlTexCoord2f(dist, 0);      rl.rlVertex3f(vEnd.x, top, vEnd.z)
        rl.rlTexCoord2f(0, 0);         rl.rlVertex3f(vStart.x, top, vStart.z)
        rl.rlEnd()
      end

      local s2 = (l.s2 and map.sectors[l.s2]) or nil
      if not s2 then
        DrawSegment(s1.fH, s1.cH, l.tex, "mid")
      else
        local cMin, cMax = math.min(s1.cH, s2.cH), math.max(s1.cH, s2.cH)
        if cMax > cMin then DrawSegment(cMin, cMax, l.texUpper or l.tex, "upper") end
        local fMin, fMax = math.min(s1.fH, s2.fH), math.max(s1.fH, s2.fH)
        if fMax > fMin then DrawSegment(fMin, fMax, l.texLower or l.tex, "lower") end
      end
    end
  end
  rl.rlSetTexture(0)
end

local function DrawFloorsCeilings(activeHit)
  local zeroVec = rl.new("Vector3", 0, 0, 0)
  local p = (math.sin(rl.GetTime() * 10) + 1) / 2
  local hCol = rl.new("Color", 255, math.floor(255 - (p * 255)), math.floor(255 - (p * 255)), 255)

  for s_id, s in ipairs(map.sectors) do
    local briteCol = rl.new("Color", s.light, s.light, s.light, 255)
    if rl.IsKeyDown(rl.KEY_B) then hCol = rl.new("Color", s.light, s.light, s.light, 255) end
    -- REMOVED: the check for s.fMesh (it is nil now)
    if s.fModel then
      -- Ensure texture is applied (prevents white textures on load)
      s.fModel.materials[0].maps[rl.MATERIAL_MAP_DIFFUSE].texture = GetTex(s.fTex)
      local isHit = (activeHit and activeHit.sector == s_id and activeHit.type == "floor")
      rl.DrawModel(s.fModel, zeroVec, 1.0, isHit and hCol or briteCol)
    end

    if s.cModel then
      s.cModel.materials[0].maps[rl.MATERIAL_MAP_DIFFUSE].texture = GetTex(s.cTex)
      local isHit = (activeHit and activeHit.sector == s_id and activeHit.type == "ceiling")
      rl.DrawModel(s.cModel, zeroVec, 1.0, isHit and hCol or briteCol)
    end
  end
end
local function Draw3dEditor()
  rl.BeginMode3D(camera)
  DrawWalls(_G.highlighted)
  DrawFloorsCeilings(_G.highlighted)
  rl.EndMode3D()
  rl.DrawRectangle(10, 10, 250, 100, {0,0,0,150})
  if _G.highlighted then --and _G.highlighted.part then
    rl.DrawText("sector: " .. _G.highlighted.sector .. " | fH: " .. map.sectors[_G.highlighted.sector].fH , 20, 20, 20, rl.WHITE)
    rl.DrawText("sector: " .. _G.highlighted.sector .. " | cH: " .. map.sectors[_G.highlighted.sector].cH , 20, 40, 20, rl.WHITE)
    rl.DrawText("sector: " .. _G.highlighted.sector .. " | light: " .. map.sectors[_G.highlighted.sector].light , 20, 60, 20, rl.WHITE)
  end
  rl.DrawCircle(editor.screenW/2, editor.screenH/2, 2, rl.LIME)
  local currentTex = GetTex(editor.texList[editor.texIdx])
  rl.DrawRectangle(editor.screenW - 122, 18, 104, 104, rl.BLACK)
  rl.DrawTexturePro(currentTex, {0,0,currentTex.width,currentTex.height}, {editor.screenW-120, 20, 100, 100}, {0,0}, 0, rl.WHITE)
  rl.DrawText(tostring(editor.texIdx), editor.screenW-120, 125, 15, rl.RAYWHITE)
end
local function Draw2dEditor()
  rl.BeginMode2D(cam2d)
  for i=-10000, editor.screenW+10000, editor.gridSize do rl.DrawLine(i,-10000, i, editor.screenH+10000, {45, 45, 45, 255}) end
  for i=-10000, editor.screenH+10000, editor.gridSize do rl.DrawLine(-10000, i, editor.screenW+10000, i, {45, 45, 45, 255}) end


  for _, l in ipairs(map.lines) do
    local p1, p2 = map.vertices[l.v1], map.vertices[l.v2]
    if p1 and p2 then
      local col = (l.s1 == 0) and rl.GRAY or rl.SKYBLUE
      -- CRITICAL SAFETY: Check if hSec is nil before comparing
      if hSec and l.s1 == hSec then col = rl.LIME end
      rl.DrawLineEx(rl.new("Vector2", p1.x, p1.z), rl.new("Vector2", p2.x, p2.z), 3, col)
    end
  end
  if selectedVertexIdx then
    rl.DrawLine(map.vertices[selectedVertexIdx].x, map.vertices[selectedVertexIdx].z, snapX, snapZ, rl.RED)
  end
  for i, v in ipairs(map.vertices) do
    rl.DrawCircle(v.x, v.z, 4, (i == selectedVertexIdx) and rl.YELLOW or rl.GOLD)
  end
  if freeVert==false then
    DrawSector2D(hSec)
    if #sectorIDS > 0 then
      for k, v in ipairs(sectorIDS) do
        DrawSelectedSector2D(v)
      end

    end
  end

  -- Draw the Knife Line
  if knifeStart then
    -- Draw start point
    rl.DrawCircle(knifeStart.x, knifeStart.z, 4, rl.RED)
    if knifeEnd then
      -- Draw the full line if both points exist
      rl.DrawLineEx(rl.new("Vector2", knifeStart.x, knifeStart.z),
        rl.new("Vector2", knifeEnd.x, knifeEnd.z), 2, rl.RED)
      rl.DrawCircle(knifeEnd.x, knifeEnd.z, 4, rl.RED)
    else
      -- Draw a dashed/faint line to the mouse to show where it's going
      rl.DrawLine(knifeStart.x, knifeStart.z, snapX, snapZ, rl.MAROON)
    end
  end
  DrawThings()
  --draw custom pointer
  local vx,vz,found = GetSnappedVertex(snapX, snapZ, editor.gridSize/2)
  if found==true then
    snapX = vx
    snapZ = vz
    siteCol = rl.new("Color", 0, 255, 0, 255)
    rl.DrawLine(snapX-20, snapZ, snapX-10, snapZ, siteCol)
    rl.DrawLine(snapX+20, snapZ, snapX+10, snapZ, siteCol)
    rl.DrawLine(snapX, snapZ-20, snapX, snapZ-10, siteCol)
    rl.DrawLine(snapX, snapZ+20, snapX, snapZ+10, siteCol)
  else
    siteCol = rl.new("Color", 255, 128, 64, 255)
  end
  if freeVert==true then
    rl.DrawLine(snapX-20, snapZ, snapX-10, snapZ, siteCol)
    rl.DrawLine(snapX+20, snapZ, snapX+10, snapZ, siteCol)
    rl.DrawLine(snapX, snapZ-20, snapX, snapZ-10, siteCol)
    rl.DrawLine(snapX, snapZ+20, snapX, snapZ+10, siteCol)
  end
  rl.DrawCircleLines(snapX,snapZ, 6, rl.RAYWHITE)


  rl.EndMode2D()

  rl.DrawRectangle(10, 10, 280, 600, {0,0,0,255})
  rl.DrawText("snapX: " .. snapX, 20, 20, 20, rl.WHITE)
  rl.DrawText("snapZ: " .. snapZ, 20, 45, 20, rl.WHITE)
  rl.DrawText("cam2d.zoom: " .. tostring(cam2d.zoom), 20, 70, 20, rl.WHITE)
  rl.DrawText("screenMouseX: " .. mousePos.x, 20, 90, 20, rl.WHITE)
  rl.DrawText("screenMouseY: " .. mousePos.y, 20, 110, 20, rl.WHITE)

  if hSec then
    rl.DrawText("hSec: " .. hSec, 20, 90, 20, rl.WHITE)
    rl.DrawText("map.sectors[hSec].fH: " .. map.sectors[hSec].fH, 20, 110, 20, rl.WHITE)
    rl.DrawText("map.sectors[hSec].cH: " .. map.sectors[hSec].cH, 20, 130, 20, rl.WHITE)
  end
  local currentTex = GetTex(editor.texList[editor.texIdx])
  rl.DrawRectangle(editor.screenW - 122, 18, 104, 104, rl.BLACK)
  rl.DrawTexturePro(currentTex, {0,0,currentTex.width,currentTex.height}, {editor.screenW-120, 20, 100, 100}, {0,0}, 0, rl.WHITE)
  rl.DrawText(tostring(editor.texIdx), editor.screenW-120, 125, 15, rl.RAYWHITE)
end
local function editor3dCamera()


end
local function Input3dEditor()
  if _G.highlighted and rl.IsKeyDown(rl.KEY_B) then
    local lit = map.sectors[_G.highlighted.sector].light
    map.sectors[_G.highlighted.sector].light = lit + wheel*10
    map.sectors[_G.highlighted.sector].light =math.clamp(map.sectors[_G.highlighted.sector].light , 0, 255)
  end
  if _G.highlighted and rl.IsKeyDown(rl.KEY_L) then
    -- If we are looking at a floor or ceiling
    if _G.highlighted.type == "floor" then
      Lift(_G.highlighted.sector, wheel , 0)
    elseif _G.highlighted.type == "ceiling" then
      Lift(_G.highlighted.sector, 0, wheel )
      -- If we are looking at a wall, we can lift the whole sector
    elseif _G.highlighted.part == "mid" then
      Lift(_G.highlighted.sector, wheel , wheel )
    end
  end
  local md = rl.GetMouseDelta()
  camRot.x = camRot.x - (md.x * 0.003)
  camRot.y = math.max(-1.5, math.min(1.5, camRot.y - (md.y * 0.003)))
  local fwd = {x=math.sin(camRot.x), z=math.cos(camRot.x)}
  local side = {x=math.cos(camRot.x), z=-math.sin(camRot.x)}
  local speed = 2.0
  if rl.IsKeyDown(rl.KEY_W) then camPos.x, camPos.z = camPos.x + fwd.x*speed, camPos.z + fwd.z*speed end
  if rl.IsKeyDown(rl.KEY_S) then camPos.x, camPos.z = camPos.x - fwd.x*speed, camPos.z - fwd.z*speed end
  if rl.IsKeyDown(rl.KEY_A) then camPos.x, camPos.z = camPos.x + side.x*speed, camPos.z + side.z*speed end
  if rl.IsKeyDown(rl.KEY_D) then camPos.x, camPos.z = camPos.x - side.x*speed, camPos.z - side.z*speed end
  if rl.IsKeyDown(rl.KEY_SPACE) then camPos.y = camPos.y + speed end
  if rl.IsKeyDown(rl.KEY_LEFT_SHIFT) then camPos.y = camPos.y - speed end
  camera.position = rl.new("Vector3", camPos.x, camPos.y, camPos.z)
  camera.target = rl.new("Vector3", camPos.x + math.sin(camRot.x)*math.cos(camRot.y), camPos.y + math.sin(camRot.y), camPos.z + math.cos(camRot.x)*math.cos(camRot.y))
  if rl.IsMouseButtonPressed(0) and _G.highlighted then
    local t = editor.texList[editor.texIdx]
    if _G.highlighted.type == "wall" then
      local l = map.lines[_G.highlighted.id]
      if _G.highlighted.part == "upper" then l.texUpper = t
      elseif _G.highlighted.part == "lower" then l.texLower = t
      else l.tex = t end
    elseif _G.highlighted.type == "floor" then map.sectors[_G.highlighted.sector].fTex = t
    elseif _G.highlighted.type == "ceiling" then map.sectors[_G.highlighted.sector].cTex = t end
  end
end

function ScriptPicker()
  local scriptDir = "scripts/"
  local pfile = io.popen("ls " .. scriptDir .. "*.lua")
  local listItems = ""

  for filename in pfile:lines() do
    -- Extract just the name for the first column
    local scriptName = filename:match("scripts/([^/]+)%.lua") or filename

    -- Open the file and read the first line
    local f = io.open(filename, "r")
    local firstLine = ""
    if f then
      firstLine = f:read("*l") or "" -- Read one line
      -- Strip the "--" from the start for a cleaner look
      firstLine = firstLine:gsub("^%-%-", ""):gsub("^%s+", "")
      f:close()
    end

    -- Format for YAD: "Column1" "Column2"
    listItems = listItems .. '"' .. scriptName .. '" "' .. firstLine .. '" '
  end
  pfile:close()

  -- Run YAD List
  local cmd = 'yad --list --title="Script Browser" --width=600 --height=400 --center ' ..
    '--column="Script Name" --column="Usage/Description" ' ..
    '--print-column=1 --separator="" ' .. listItems

  local handle = io.popen(cmd)
  local result = handle:read("*a")
  handle:close()

  if result ~= "" then
    -- Return the selected script name (stripping newline)
    return result:gsub("%s+$", "")
  end
  return nil
end
local function Input2dEditor()
  -- handles mouse visibility for hud-menu
  if mousePos.x<280 then
    rl.ShowCursor()
  else
    rl.HideCursor()
    if hSec and rl.IsKeyPressed(rl.KEY_F) then
      if #sectorIDS == 0 then
        local num = tonumber(LinuxPrompt('', 'enter floor height',map.sectors[hSec].fH))
        Set(hSec, num, map.sectors[hSec].cH)
      else
        local num = tonumber(LinuxPrompt('', 'enter floor height',0))
        for k, v in ipairs(sectorIDS) do
          Set(v, num, map.sectors[v].cH)
        end
      end
    end

    if hSec and rl.IsKeyPressed(rl.KEY_C) then
      if #sectorIDS == 0 then
        local num = tonumber(LinuxPrompt('', 'enter ceiling height',map.sectors[hSec].cH))
        Set(hSec, map.sectors[hSec].fH , num)
      else
        local num = tonumber(LinuxPrompt('', 'enter ceiling height',0))
        for k, v in ipairs(sectorIDS) do
          Set(v, map.sectors[v].fH , num)
        end
      end
    end
    if hSec and rl.IsKeyPressed(rl.KEY_R) then
      if #sectorIDS == 0 then
        local num = tonumber(LinuxPrompt('', 'enter sector height',map.sectors[hSec].fH))
        Set(hSec, num , num +64)
      else
        local num = tonumber(LinuxPrompt('', 'enter sector height',0))
        for k, v in ipairs(sectorIDS) do
          Set(v, num , num +64)
        end
      end
    end
    if hSec and rl.IsKeyPressed(rl.KEY_T) then
      MakeThing('none')
    end
    if hSec and rl.IsKeyPressed(rl.KEY_M) then
      MakeThing('monster')
    end
    if  rl.IsKeyDown(rl.KEY_RIGHT) then
      cam2d.target.x = cam2d.target.x + editor.gridSize
    end
    if  rl.IsKeyDown(rl.KEY_LEFT) then
      cam2d.target.x = cam2d.target.x - editor.gridSize
    end
    if  rl.IsKeyDown(rl.KEY_UP) then
      cam2d.target.y = cam2d.target.y - editor.gridSize
    end
    if  rl.IsKeyDown(rl.KEY_DOWN) then
      cam2d.target.y = cam2d.target.y + editor.gridSize
    end
    if rl.IsKeyDown(rl.KEY_Z)then
      if wheel ~= 0 then
        local mouseWorldPos = rl.GetScreenToWorld2D(rl.GetMousePosition(), cam2d)
        cam2d.target = mouseWorldPos
        cam2d.offset = rl.GetMousePosition()
        local zoomIncrement = 0.125
        cam2d.zoom = cam2d.zoom + (wheel * zoomIncrement)
        if cam2d.zoom < 0.125 then cam2d.zoom = 0.125 end
      end
      if rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT) then
        local delta = rl.GetMouseDelta()
        -- Scale the movement by zoom so panning feels consistent at all levels
        delta.x = delta.x * (-1.0 / cam2d.zoom)
        delta.y = delta.y * (-1.0 / cam2d.zoom)

        cam2d.target.x = cam2d.target.x + delta.x
        cam2d.target.y = cam2d.target.y + delta.y
      end
    end
    if hSec and rl.IsKeyPressed(rl.KEY_B) then
      rl.EnableCursor()
      local num = tonumber(LinuxPrompt('','enter sector light', tostring(map.sectors[hSec].light)))
      map.sectors[hSec].light = num
      rl.DisableCursor()
    end
    if hSec and rl.IsKeyPressed(rl.KEY_INSERT) then
      HealMapTable(map, 1)
      BakeSector()
      AutoStitchPortals()
      FixSectors()
    end
    if rl.IsKeyPressed(rl.KEY_END) or rl.IsKeyDown(rl.KEY_TAB) or rl.IsKeyDown(rl.KEY_Z) then
      -- 1. Clear the Knife Tool
      knifeStart = nil
      knifeEnd = nil
      -- Reset highlight so we don't try to split a non-existent selection
      hSec = nil
      -- 2. Remove any lines that don't belong to a sector (s1 == 0 or nil)
      for i = #map.lines, 1, -1 do
        local l = map.lines[i]
        if not l.s1 or l.s1 == 0 then
          table.remove(map.lines, i)
        end
      end
      -- 3. Clean up the vertices left behind by those deleted lines
      local usedVerts = {}
      for _, l in ipairs(map.lines) do
        usedVerts[l.v1] = true
        usedVerts[l.v2] = true -- Fixed typo here from 'usedIndices'
      end
      local newVertices = {}
      local oldToNew = {}
      for i, v in ipairs(map.vertices) do
        if usedVerts[i] then
          table.insert(newVertices, v)
          oldToNew[i] = #newVertices
        end
      end
      -- Update the remaining lines to the new vertex indices
      for _, l in ipairs(map.lines) do
        if oldToNew[l.v1] and oldToNew[l.v2] then
          l.v1 = oldToNew[l.v1]
          l.v2 = oldToNew[l.v2]
        end
      end
      map.vertices = newVertices
      -- 4. Reset selection so you aren't still "dragging" a line
      selectedVertexIdx = nil

    end
    if not rl.IsKeyDown(rl.KEY_TAB) then
      -- Safety: Re-evaluate hSec constantly so it doesn't hold a deleted ID
      hSec = (not editor.view3D and not selectedVertexIdx) and GetSectorAt(worldMouse.x, worldMouse.y) or nil
      selectedThing = nil
    else
      hSec = nil
      SelectThingAtMouse()
      if rl.IsKeyDown(rl.KEY_R) and selectedThing then
        map.things[selectedThing].rotation = (map.things[selectedThing].rotation or 0) + (wheel * 5)
      end
      if rl.IsKeyPressed(rl.KEY_S) and selectedThing then
        rl.ShowCursor()
        local num = LinuxScriptPrompt('', 'enter thing scipt',map.things[selectedThing].script)
        if num ~= "" then map.things[selectedThing].script = num end
        rl.HideCursor()
      end
      if rl.IsKeyPressed(rl.KEY_N) and selectedThing then
        rl.EnableCursor()
        local num = LinuxPrompt('', 'enter thing id',map.things[selectedThing].id)
        if num ~= "" then map.things[selectedThing].id = num end
        rl.DisableCursor()
      end
      if rl.IsKeyPressed(rl.KEY_I) and selectedThing then
        if map.things[selectedThing].kind=='panel' or map.things[selectedThing].kind=='shooter' or map.things[selectedThing].kind=='cube' or map.things[selectedThing].kind=='carpet' then
          map.things[selectedThing].icon = editor.texIdx
        end
      end
      if rl.IsKeyReleased(rl.KEY_K) and selectedThing then

        rl.EnableCursor()
        --local num = LinuxPrompt('', 'enter thing kind',map.things[selectedThing].kind)
        local num = KindPicker(map.things[selectedThing].kind)
        if num ~= "" then
          map.things[selectedThing].kind = num
          -- currently known kinds
          if num=='p1start' then map.things[selectedThing].icon = 57 end
          if num=='p2start' then map.things[selectedThing].icon = 58 end
          if num=='monster' then map.things[selectedThing].icon = 2 end
          if num=='shooter' then map.things[selectedThing].icon = 59 end
        end
        rl.DisableCursor()

      end
      if rl.IsKeyPressed(rl.KEY_C) and selectedThing then
        local num = LinuxPrompt('', 'enter thing id',map.things[selectedThing].icon)
        if num ~= "" then map.things[selectedThing].icon = tonumber(num) end
      end

      if rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT) then
        DragThing(selectedThing)
      end

    end
    -- regular drawing lines
    if rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and not rl.IsKeyDown(rl.KEY_TAB) and not rl.IsKeyDown(rl.KEY_Z) and not rl.IsKeyDown(rl.KEY_P) then
      hover = nil
      for i, v in ipairs(map.vertices) do
        if (v.x-mousePos.x)^2 + (v.z-mousePos.y)^2 < 150 then hover = i break end
      end
      if hover then
        if selectedVertexIdx and selectedVertexIdx ~= hover then
          table.insert(map.lines, {v1=selectedVertexIdx, v2=hover, s1=0, tex=editor.texList[1]})
        end
        selectedVertexIdx = hover
      else
        table.insert(map.vertices, {x=snapX, z=snapZ})
        if selectedVertexIdx then table.insert(map.lines, {v1=selectedVertexIdx, v2=#map.vertices, s1=0, tex=editor.texList[1]}) end
        selectedVertexIdx = #map.vertices
      end
    end
    -- selecting multiple sectors
    if hSec and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and rl.IsKeyDown(rl.KEY_P) then
      --sectorIDS
      table.insert(sectorIDS,hSec)
    end
    if rl.IsKeyPressed(rl.KEY_BACKSPACE) then

      --for k, v in ipairs(sectorIDS) do
      --   print(k, v)
      -- end
      sectorIDS = {}
    end
    if rl.IsMouseButtonPressed(1) and not rl.IsKeyDown(rl.KEY_TAB) then -- Right Click
      KnifeSector()
    end
    if rl.IsKeyPressed(rl.KEY_ENTER) then
      BakeSector()
      setTimeout(1, function()
        HealMapTable(map, 1)
        BakeSector()
        AutoStitchPortals()
        FixSectors()
      end)
    end
    if rl.IsKeyDown(rl.KEY_LEFT_CONTROL) and rl.IsKeyPressed(rl.KEY_O) then
      local path = OpenMapDialog(mapPath)
      if path then
        print("Loading: " .. path)
        mapPath = path
        LoadMap(path) -- Your existing map loading function
      end
    end
    if rl.IsKeyDown(rl.KEY_LEFT_CONTROL) and rl.IsKeyPressed(rl.KEY_S) then
      rl.EnableCursor()
      local path = SaveMapDialog(mapPath)
      if path then
        print("Saving to: " .. path)
        SaveMap(path) -- Your existing map saving function
        rl.DisableCursor()
      end
    end
    if rl.IsKeyPressed(rl.KEY_F10) then
      rl.EnableCursor()

      os.execute("./raylua_s ./gameEngine.lua " .. mapPath)
    end
    -- Delete Sector Call
    if rl.IsKeyPressed(rl.KEY_DELETE) and selectedThing then
      table.remove(map.things, selectedThing)
    end
    if rl.IsKeyPressed(rl.KEY_DELETE) and hSec then
      DeleteSector(hSec)
      hSec = nil -- Immediate clear
      -- 1. Clear the Knife Tool
      knifeStart = nil
      knifeEnd = nil
      -- Reset highlight so we don't try to split a non-existent selection
      hSec = nil
      -- 2. Remove any lines that don't belong to a sector (s1 == 0 or nil)
      for i = #map.lines, 1, -1 do
        local l = map.lines[i]
        if not l.s1 or l.s1 == 0 then
          table.remove(map.lines, i)
        end
      end
      -- 3. Clean up the vertices left behind by those deleted lines
      local usedVerts = {}
      for _, l in ipairs(map.lines) do
        usedVerts[l.v1] = true
        usedVerts[l.v2] = true -- Fixed typo here from 'usedIndices'
      end
      local newVertices = {}
      local oldToNew = {}
      for i, v in ipairs(map.vertices) do
        if usedVerts[i] then
          table.insert(newVertices, v)
          oldToNew[i] = #newVertices
        end
      end
      -- Update the remaining lines to the new vertex indices
      for _, l in ipairs(map.lines) do
        if oldToNew[l.v1] and oldToNew[l.v2] then
          l.v1 = oldToNew[l.v1]
          l.v2 = oldToNew[l.v2]
        end
      end
      map.vertices = newVertices
      -- 4. Reset selection so you aren't still "dragging" a line
      selectedVertexIdx = nil
    end
    if rl.IsKeyPressed(rl.KEY_ENTER) and knifeStart and knifeEnd then
      KnifeCut()
      setTimeout(1, function()
        HealMapTable(map, 1)
        BakeSector()
        AutoStitchPortals()
        FixSectors()
      end)

    end
    if rl.IsKeyPressed(rl.KEY_P) then  end
  end
end


local function Main() --[[JUST HERE TO BE ABLE TO FIND THE WINDOWSHOULD CLOSE IN THE SYMBOLS LIST IN GEANY LOL!! ]]end
--LoadMap('map.lua')
while not rl.WindowShouldClose() do
  -- used in both 2d and 3d so these go here
  updateTimers(rl.GetFrameTime())
  _G.highlighted = LookAt()
  mousePos = GetWorldMouse()
  worldMouse = rl.GetScreenToWorld2D(mousePos, cam2d)
  if freeVert==false then
    snapX = math.floor((worldMouse.x + editor.gridSize/2) / editor.gridSize) * editor.gridSize
    snapZ = math.floor((worldMouse.y + editor.gridSize/2) / editor.gridSize) * editor.gridSize
  else
    snapX = worldMouse.x
    snapZ = worldMouse.y
  end
  wheel = rl.GetMouseWheelMove()
  if rl.IsKeyPressed(rl.KEY_V) then
    freeVert = not freeVert
  end
  if rl.IsKeyDown(rl.KEY_I) then
    editor.texIdx = editor.texIdx - wheel
    if editor.texIdx > #editor.texList then editor.texIdx = 1 end
    if editor.texIdx < 1 then editor.texIdx = #editor.texList end
  end
  if rl.IsKeyPressed(rl.KEY_Q) then
    editor.view3D = not editor.view3D
    if editor.view3D then
      rl.DisableCursor()
      camPos.x, camPos.z = worldMouse.x, worldMouse.y
    else
      --rl.SetMousePosition(snapX, snapZ)
      rl.EnableCursor()
      rl.HideCursor()
    end
  end
  rl.BeginDrawing()
  rl.ClearBackground(backgroundColor)
  if editor.view3D then
    Draw3dEditor()
    Input3dEditor()

  else

    Draw2dEditor()

    Input2dEditor()

  end
  rl.EndDrawing()

end

rl.CloseWindow()

