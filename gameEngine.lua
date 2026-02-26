-- TSnake41/raylib-lua
require"timers"

--preload Audio
something = 12345
rl.InitAudioDevice()
boomStick = rl.LoadSound("sounds/Shotgun_Shot-001.wav")
ouch = rl.LoadSound("sounds/Enemy_Robot_Death-009.wav")
--precompile scripts
function LoadAllScripts()
  -- ls scripts/*.lua returns the full path: scripts/flicker.lua
  local popen = io.popen
  local pfile = popen("ls scripts/*.lua 2>/dev/null") -- 2>/dev/null hides errors if folder is empty

  if not pfile then return end

  for fullPath in pfile:lines() do
    -- 1. Extract just the name (e.g., "flicker") from "scripts/flicker.lua"
    -- This pattern looks for the text between the last / and the .lua
    local scriptName = fullPath:match("scripts/([^/]+)%.lua")

    -- 2. Read the file content using the fullPath provided by ls
    local file = io.open(fullPath, "r")
    if file then
      local content = file:read("*all")
      file:close()

      -- 3. Compile
      local func, err = load(content)
      if func then
        _G[scriptName] = func
        print("Loaded script: " .. scriptName)
      else
        print("Error compiling " .. scriptName .. ": " .. err)
      end
    else
      print("Failed to open file: " .. fullPath)
    end
  end
  pfile:close()
end

LoadAllScripts()
rl.SetMasterVolume(1.0)
bulletHoles = {}
map = { vertices = {}, lines = {}, sectors = {}, things = {} }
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
textures = GetImagesFolder()
texList = {}
local loaded = {}
for name, _ in pairs(textures) do table.insert(texList, name) end
table.sort(texList)
function GetTex(name)
  return loaded[name] or loaded[texList[1]] or loaded["DEFAULT"]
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
function IsPointInRect(px, py, rx, ry, rw, rh)
  return px >= rx and
    px <= (rx + rw) and
    py >= ry and
    py <= (ry + rh)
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
function pointDistance(p1, p2)
  local dx = p2.x - p1.x
  local dy = p2.y - p1.y
  local dz = p2.z - p1.z

  return math.sqrt(dx * dx + dy * dy + dz * dz)
end
function GetThingFacingHit(thing)
  if not thing then return nil end

  -- 1. Setup the Ray
  local angleRad = (thing.rotation or 0) * (math.pi / 180)
  local rayLength = 2000
  local rayStart = { x = thing.x, z = thing.z }
  local rayEnd = {
    x = thing.x + math.cos(angleRad) * rayLength,
    z = thing.z + math.sin(angleRad) * rayLength
  }

  local closestDist = rayLength
  local bestHit = nil

  -- 2. Scan all lines
  for i, line in ipairs(map.lines) do
    -- IGNORE PORTALS: Only process if s2 is 0 or nil (solid wall)
    if not line.s2 or line.s2 == 0 then
      local v1 = map.vertices[line.v1]
      local v2 = map.vertices[line.v2]

      if v1 and v2 then
        local hit = GetLineIntersection(rayStart, rayEnd, v1, v2)

        if hit then
          local dx = hit.x - thing.x
          local dz = hit.z - thing.z
          local dist = math.sqrt(dx*dx + dz*dz)

          if dist < closestDist then
            closestDist = dist

            -- Calculate the wall angle so the decal knows how to rotate
            -- We use the wall's vector (v2 - v1)
            local wallAngle = math.atan2(v2.z - v1.z, v2.x - v1.x) * (180 / math.pi)

            bestHit = {
              x = hit.x,
              z = hit.z,
              dist = dist,
              wallAngle = wallAngle,
              lineIdx = i
            }
          end
        end
      end
    end
  end

  return bestHit
end
-- Helper to intersect a ray (px,pz -> dirX,dirZ) with a line (v1,v2)
local function GetRayLineIntersection(px, pz, dx, dz, v1, v2)
  local x1, z1 = v1.x, v1.z
  local x2, z2 = v2.x, v2.z

  local den = (x1 - x2) * dz - (z1 - z2) * dx
  if math.abs(den) < 0.0001 then return nil end -- Parallel

  local t = ((x1 - px) * dz - (z1 - pz) * dx) / den
  local u = -((x1 - x2) * (z1 - pz) - (z1 - z2) * (x1 - px)) / den

  -- If t is between 0-1, it hit the wall segment. If u > 0, it's in front of the ray.
  if t >= 0 and t <= 1 and u > 0 then
    return {
      x = x1 + t * (x2 - x1),
      z = z1 + t * (z2 - z1),
      dist = u
    }
  end
  return nil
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
function GetCurrentSector(x, z)
  for s_id, _ in pairs(map.sectors) do
    if IsPointInSector(x, z, s_id) then return s_id end
  end
  return nil
end
function MoveTowards(current, target, maxDistance)
  -- 1. Calculate the vector from current to target
  local dx = target.x - current.x
  local dy = (target.y or 0) - (current.y or 0)
  local dz = target.z - current.z

  -- 2. Find the total distance to the target
  local totalDist = math.sqrt(dx*dx + dy*dy + dz*dz)

  -- 3. If we are already closer than the maxDistance, just return the target
  -- This prevents "overshooting" if you use this for AI or projectiles
  if totalDist <= maxDistance or totalDist < 0.0001 then
    return { x = target.x, y = target.y or 0, z = target.z }
  end

  -- 4. Normalize and scale to the move distance
  local ux = dx / totalDist
  local uy = dy / totalDist
  local uz = dz / totalDist

  return {
    x = current.x + (ux * maxDistance),
    y = (current.y or 0) + (uy * maxDistance),
    z = current.z + (uz * maxDistance)
  }
end
function GetCameraLookAtAny()
  local wallDirX = -math.sin(camRot.x) * math.cos(camRot.y)
  local wallDirZ = -math.cos(camRot.x) * math.cos(camRot.y)
  local rawDirX = math.sin(camRot.x) * math.cos(camRot.y)
  local rawDirZ = math.cos(camRot.x) * math.cos(camRot.y)
  local dirY = math.sin(camRot.y)

  local curSecID = GetCurrentSector(camPos.x, camPos.z)
  if not curSecID then return nil end

  local closestHit = nil
  local minDist = 5000

  -- 1. WALLS (Existing logic, works great)
  for _, l in ipairs(map.lines) do
    repeat
      local v1, v2 = map.vertices[l.v1], map.vertices[l.v2]
      if not v1 or not v2 then break end
      local hit = GetRayLineIntersection(camPos.x, camPos.z, wallDirX, wallDirZ, v1, v2)
      if hit and hit.dist > 0.1 and hit.dist < minDist then
        local hitY = camPos.y + (dirY * hit.dist)
        local s1 = map.sectors[l.s1]
        if not s1 then break end
        local isSolid = true
        if l.s2 and l.s2 > 0 then
          local s2 = map.sectors[l.s2]
          if hitY > s2.fH and hitY < s2.cH then isSolid = false end
        end
        if isSolid and hitY >= (s1.fH - 0.1) and hitY <= (s1.cH + 0.1) then
          minDist = hit.dist
          local dx, dz = v2.x - v1.x, v2.z - v1.z
          local mag = math.sqrt(dx*dx + dz*dz)
          local nx, nz = -dz/mag, dx/mag
          if (camPos.x - v1.x) * nx + (camPos.z - v1.z) * nz < 0 then nx, nz = -nx, -nz end
          closestHit = { pos = {x = hit.x, y = hitY, z = hit.z}, normal = {x = nx, y = 0, z = nz}, dist = hit.dist }
        end
      end
    until true
  end

  -- 2. FLOORS / CEILINGS (Iterate sectors to find hits further away)
  if math.abs(dirY) > 0.0001 then
    for s_id, s in ipairs(map.sectors) do
      local targetY = (dirY > 0) and s.cH or s.fH
      local distToPlane = (targetY - camPos.y) / dirY

      if distToPlane > 0 and distToPlane < minDist then
        local hitX = camPos.x + rawDirX * distToPlane
        local hitZ = camPos.z + rawDirZ * distToPlane

        -- Check if the projected hit is actually inside this specific sector's boundaries
        if IsPointInSector(hitX, hitZ, s_id) then
          minDist = distToPlane
          closestHit = {
            pos = {x = hitX, y = targetY, z = hitZ},
            normal = {x = 0, y = (dirY > 0 and -1 or 1), z = 0},
            dist = distToPlane
          }
        end
      end
    end
  end

  return closestHit
end
function GetCameraLookAtBillboard(billboardList)
  -- 1. Use the "Raw" direction vectors we established earlier
  local dirX = math.sin(camRot.x) * math.cos(camRot.y)
  local dirY = math.sin(camRot.y)
  local dirZ = math.cos(camRot.x) * math.cos(camRot.y)

  local closestIdx = nil
  local minDist = 5000

  for i, b in ipairs(billboardList) do
    -- 2. Ray-Sphere Intersection Math
    -- We treat the billboard as a sphere with a radius (size/2)

    local radius = (b.size or 2.0) * 0.5
    if b.kind =='monster' then
      radius = 16
    end
    -- Vector from camera to billboard center
    local ocX = camPos.x - b.x
    local ocY = camPos.y - b.y-10
    local ocZ = camPos.z - b.z

    local b_val = (ocX * dirX + ocY * dirY + ocZ * dirZ)
    local c_val = (ocX * ocX + ocY * ocY + ocZ * ocZ) - (radius * radius)
    local discriminant = (b_val * b_val) - c_val

    if discriminant > 0 then
      local dist = -b_val - math.sqrt(discriminant)
      if dist > 0.1 and dist < minDist then
        minDist = dist
        closestIdx = i
      end
    end
  end

  return closestIdx, minDist
end
function BakeSector(existing_id)
  local targetID = existing_id or (#map.sectors + 1)
  local sectorLines = {}
  -- Identify lines and FORCE them to the current texture
  local currentTex = texList[texIdx]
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
      fTex = (existing_id and map.sectors[existing_id] and map.sectors[existing_id].fTex) or texList[texIdx],
      cTex = (existing_id and map.sectors[existing_id] and map.sectors[existing_id].cTex) or texList[texIdx]
    }

    sData.fModel.materials[0].maps[rl.MATERIAL_MAP_DIFFUSE].texture = GetTex(sData.fTex)
    sData.cModel.materials[0].maps[rl.MATERIAL_MAP_DIFFUSE].texture = GetTex(sData.cTex)
    if existing_id then map.sectors[existing_id] = sData else table.insert(map.sectors, sData) end
    if not existing_id then selectedVertexIdx = nil end
  end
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
function getThing(id)
  local this = nil
  for i = #map.things, 1, -1 do
    if map.things[i].id==id then
      this = i
    end
    -- the index of map.things[]
    return i
  end
end
local function DrawThings()
  for i = #map.things, 1, -1 do
    if map.things[i].kind == 'cube' then
      local size = map.things[i].size/2 or 32
      local sec = map.sectors[GetCurrentSector(map.things[i].x, map.things[i].z)]
      local pos = rl.new("Vector3", map.things[i].x, map.things[i].y+size, map.things[i].z)
      local tex = GetTex(texList[map.things[i].icon])
      local tint = {sec.light,sec.light,sec.light,255}
      _G.thingModel.materials[0].maps[rl.MATERIAL_MAP_DIFFUSE].texture = tex
      rl.DrawModelEx(_G.thingModel, pos, {0, 1, 0}, map.things[i].rotation, {size, size, size}, tint)
      --cube falling to sector floor
      --if map.things[i].y > sec.fH then  map.things[i].y = map.things[i].y - 1 end
    end
    if map.things[i].kind =='monster' then
      local myTex = GetTex(texList[map.things[i].icon])
      local frames = {GetTex(texList[1]),GetTex(texList[2]),GetTex(texList[3]),GetTex(texList[4])}

      local sec = map.sectors[GetCurrentSector(map.things[i].x, map.things[i].z)]
      local position = rl.new("Vector3", map.things[i].x, sec.fH+16, map.things[i].z) -- Example coordinates
      local size = 32.0
      local tint = {sec.light,sec.light,sec.light,255}
      local frm = math.floor(map.things[i].frameIndex)
      local frmNum = #map.things[i].frames
      if frm>frmNum then frm=1 ; map.things[i].frameIndex = 1 end
      rl.DrawBillboard(camera, map.things[i].frames[frm], position, size, tint)
      map.things[i].frameIndex = map.things[i].frameIndex + (1/15)
    end
    if map.things[i].kind == 'decal' then
      local sec = map.sectors[GetCurrentSector(map.things[i].x, map.things[i].z)]
      local t = map.things[i]
      local tId,hSIZE = t.id:match("([^,]+),([^,]+)")
      --t.id = tId
      --print(hSIZE)
      local halfSize = tonumber(hSIZE)/2
      local rad = t.rotation * (math.pi / 180)
      local cosR = math.cos(rad) * halfSize
      local sinR = math.sin(rad) * halfSize

      -- 1. Get the Raw corners
      local p = {
        { x = t.x + cosR, y = t.y - halfSize, z = t.z + sinR }, -- BR
        { x = t.x - cosR, y = t.y - halfSize, z = t.z - sinR }, -- BL
        { x = t.x - cosR, y = t.y + halfSize, z = t.z - sinR }, -- TL
        { x = t.x + cosR, y = t.y + halfSize, z = t.z + sinR }  -- TR
      }

      -- 2. THE FIX: Nudge every vertex toward the camera by a small percentage
      -- This ensures the decal is ALWAYS logically closer than the wall it sits on.
      for j = 1, 4 do
        local dirX = camPos.x - p[j].x
        local dirY = camPos.y - p[j].y
        local dirZ = camPos.z - p[j].z

        -- Nudge it 2% closer to the player
        p[j].x = p[j].x + (dirX * 0.02)
        p[j].y = p[j].y + (dirY * 0.02)
        p[j].z = p[j].z + (dirZ * 0.02)
      end

      local decalTex = GetTex(texList[t.icon])
      rl.rlSetTexture(decalTex.id)
      rl.rlBegin(rl.RL_QUADS)
      rl.rlColor4ub(sec.light, sec.light, sec.light, 255)
      rl.rlTexCoord2f(1, 1); rl.rlVertex3f(p[1].x, p[1].y, p[1].z)
      rl.rlTexCoord2f(0, 1); rl.rlVertex3f(p[2].x, p[2].y, p[2].z)
      rl.rlTexCoord2f(0, 0); rl.rlVertex3f(p[3].x, p[3].y, p[3].z)
      rl.rlTexCoord2f(1, 0); rl.rlVertex3f(p[4].x, p[4].y, p[4].z)
      rl.rlEnd()
      rl.rlSetTexture(0)
    end
    if map.things[i].kind == 'carpet' then
      local t = map.things[i]
      local curSecID = GetCurrentSector(t.x, t.z)
      if curSecID then
        local sec = map.sectors[curSecID]
        -- 1. Parsing
        local tId, hSIZE = t.id:match("([^,]+),([^,]+)")
        local halfSize = tonumber(hSIZE)/2 or 16
        local texIndex = t.icon
        -- 2. Math
        local rad = t.rotation * (math.pi / 180)
        local s = math.sin(rad)
        local c = math.cos(rad)
        local py = sec.fH + 0.2
        -- Calculate Corners
        local x1, z1 = ( halfSize*c -  halfSize*s), ( halfSize*s +  halfSize*c)
        local x2, z2 = (-halfSize*c -  halfSize*s), (-halfSize*s +  halfSize*c)
        local x3, z3 = (-halfSize*c - -halfSize*s), (-halfSize*s + -halfSize*c)
        local x4, z4 = ( halfSize*c - -halfSize*s), ( halfSize*s + -halfSize*c)

        local p1 = {x = t.x + x1, y = py, z = t.z + z1}
        local p2 = {x = t.x + x2, y = py, z = t.z + z2}
        local p3 = {x = t.x + x3, y = py, z = t.z + z3}
        local p4 = {x = t.x + x4, y = py, z = t.z + z4}
        -- 3. The Render Fix
        local carpetTex = GetTex(texList[texIndex])

        rl.rlBegin(rl.RL_QUADS)
        if carpetTex then
          rl.rlSetTexture(carpetTex.id)
          rl.rlColor4ub(sec.light, sec.light, sec.light, 255)
        else
          -- If no texture is found, draw a solid RED square
          rl.rlColor4ub(255, 0, 0, 255)
        end
        -- SWAPPED ORDER (4 -> 3 -> 2 -> 1) to flip the "face"
        rl.rlTexCoord2f(1, 1); rl.rlVertex3f(p4.x, py, p4.z)
        rl.rlTexCoord2f(0, 1); rl.rlVertex3f(p3.x, py, p3.z)
        rl.rlTexCoord2f(0, 0); rl.rlVertex3f(p2.x, py, p2.z)
        rl.rlTexCoord2f(1, 0); rl.rlVertex3f(p1.x, py, p1.z)
        rl.rlEnd()
        rl.rlSetTexture(0)
      end
    end
    if map.things[i].kind == 'panel' then
      local t = map.things[i]
      local curSecID = GetCurrentSector(t.x, t.z)
      if curSecID then
        local sec = map.sectors[curSecID]
        -- 1. Parsing
        local tId, hSIZE = t.id:match("([^,]+),([^,]+)")
        local halfSize = tonumber(hSIZE)/2 or 16
        local texIndex = t.icon
        -- 2. Math
        local rad = t.rotation * (math.pi / 180)
        local s = math.sin(rad)
        local c = math.cos(rad)
        local py = sec.cH - 0.2
        -- Calculate Corners
        local x1, z1 = ( halfSize*c -  halfSize*s), ( halfSize*s +  halfSize*c)
        local x2, z2 = (-halfSize*c -  halfSize*s), (-halfSize*s +  halfSize*c)
        local x3, z3 = (-halfSize*c - -halfSize*s), (-halfSize*s + -halfSize*c)
        local x4, z4 = ( halfSize*c - -halfSize*s), ( halfSize*s + -halfSize*c)

        local p1 = {x = t.x + x1, y = py, z = t.z + z1}
        local p2 = {x = t.x + x2, y = py, z = t.z + z2}
        local p3 = {x = t.x + x3, y = py, z = t.z + z3}
        local p4 = {x = t.x + x4, y = py, z = t.z + z4}
        -- 3. The Render Fix
        local carpetTex = GetTex(texList[texIndex])

        rl.rlBegin(rl.RL_QUADS)
        if carpetTex then
          rl.rlSetTexture(carpetTex.id)
          rl.rlColor4ub(sec.light, sec.light, sec.light, 255)
        else
          -- If no texture is found, draw a solid RED square
          rl.rlColor4ub(255, 0, 0, 255)
        end
        -- SWAPPED ORDER (4 -> 3 -> 2 -> 1) to flip the "face"
        rl.rlTexCoord2f(1, 0); rl.rlVertex3f(p1.x, py, p1.z)
        rl.rlTexCoord2f(0, 0); rl.rlVertex3f(p2.x, py, p2.z)
        rl.rlTexCoord2f(0, 1); rl.rlVertex3f(p3.x, py, p3.z)
        rl.rlTexCoord2f(1, 1); rl.rlVertex3f(p4.x, py, p4.z)
        rl.rlEnd()
        rl.rlSetTexture(0)
      end
    end
    local scriptStr = map.things[i].script -- e.g., "flicker(i,8)"

    if scriptStr ~= 'none' then
      -- 1. Split name and args. Pattern captures "flicker" and "i,8"
      local funcName, argStr = scriptStr:match("([^(]+)%(([^)]*)%)")

      -- If the pattern didn't match, it might just be a simple name like "flicker"
      if not funcName then
        funcName = scriptStr
        argStr = ""
      end

      local func = _G[funcName]
      if func then
        if argStr ~= "" then
          -- 2. Handle the "i" keyword and other numbers
          local args = {}
          for val in argStr:gmatch("([^,]+)") do
            val = val:gsub("%s+", "") -- Remove spaces
            if val == "i" then
              table.insert(args, i) -- Pass the actual thing index
            elseif tonumber(val) then
              table.insert(args, tonumber(val)) -- Pass numbers
            else
              table.insert(args, val) -- Pass as string
            end
          end
          -- 3. Call with unpacked arguments
          func(unpack(args))
        else
          -- No arguments in parentheses, just pass the index 'i' by default
          func(i)
        end
      else
        print("Script not found: " .. tostring(funcName))
      end
    end
  end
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
function BillboardInit(thing)
  local data = thing.id
  local name_part, frames_part = string.match(data, "(%w+),({.*})")
  local name = name_part
  local frames = {}
  if frames_part then
    for num in string.gmatch(frames_part, "%d+") do
      table.insert(frames, tonumber(num))
    end
  end
  thing.id = name
  thing.frames={}
  for i = 1,#frames, 1 do
    table.insert(thing.frames, GetTex(texList[frames[i]]))
  end
  thing.frameIndex=1
end

local function LoadThings()
  if  map.things then
    for i = #map.things, 1, -1 do
      if map.things[i].kind =='p1start' then
        camPos = {x = map.things[i].x, y = 48, z = map.things[i].z}
      end
      if map.things[i].kind =='monster' then
        BillboardInit(map.things[i])
      end
      --local dname, dscript, mySize = input:match("([^,]+),([^,]+),([^,]+)")
      if map.things[i].kind =='cube' then
        local dname, size = map.things[i].id:match("([^,]+),([^,]+)")
        map.things[i].size = tonumber(size)
        map.things[i].id = dname
      end
    end
  end
end
function LoadMap(path)
  -- Strip spaces AND literal quotes that might have come from the command line
  path = path:gsub("%s+", ""):gsub('"', ""):gsub("'", "")

  print("Attempting to load: [" .. path .. "]")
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
  LoadThings()
end

local function GetWallNormal(v1, v2, isClockwise)
  local dx = v2.x - v1.x
  local dz = v2.z - v1.z
  local len = math.sqrt(dx*dx + dz*dz)
  if len == 0 then return {x=0, z=0} end

  -- Normalize the wall vector
  dx, dz = dx/len, dz/len

  -- Perpendicular vector
  -- If CW, the right-hand normal points 'in'.
  -- If CCW, the left-hand normal points 'in'.
  if isClockwise then
    return { x = -dz, z = dx }
  else
    return { x = dz, z = -dx }
  end
end
function distanceFrom(x1, y1, x2, y2)
  local dx = x1 - x2
  local dy = y1 - y2
  return math.sqrt(dx * dx + dy * dy)
end

local camRadius = 4.0
local stepHeight = 18.0
local trigger = false
local function FpsControl()
  -- 1. Look & Input
  local md = rl.GetMouseDelta()
  camRot.x = camRot.x - (md.x * 0.003)
  camRot.y = math.max(-1.5, math.min(1.5, camRot.y - (md.y * 0.003)))

  local fwd = {x = math.sin(camRot.x), z = math.cos(camRot.x)}
  local side = {x = math.cos(camRot.x), z = -math.sin(camRot.x)}
  local speed = 2.0

  local vx, vz = 0, 0
  if rl.IsKeyDown(rl.KEY_W) then vx = vx + fwd.x * speed; vz = vz + fwd.z * speed end
  if rl.IsKeyDown(rl.KEY_S) then vx = vx - fwd.x * speed; vz = vz - fwd.z * speed end
  if rl.IsKeyDown(rl.KEY_A) then vx = vx + side.x * speed; vz = vz + side.z * speed end
  if rl.IsKeyDown(rl.KEY_D) then vx = vx - side.x * speed; vz = vz - side.z * speed end

  --gamepad code
  if rl.IsGamepadAvailable(1) then
    local a0 = rl.GetGamepadAxisMovement(1, 0)
    local a1 = rl.GetGamepadAxisMovement(1, 1)
    local a2 = rl.GetGamepadAxisMovement(1, 2)
    local a3 = rl.GetGamepadAxisMovement(1, 3)
    local a5 = rl.GetGamepadAxisMovement(1, 5)
    if a0<0.1 and a0>-0.1 then a0 = 0 end
    if a1<0.1 and a1>-0.1 then a1 = 0 end
    if a2<0.1 and a2>-0.1 then a2 = 0 end
    if a3<0.1 and a3>-0.1 then a3 = 0 end
    vx = vx + fwd.x * a1 * -speed;
    vz = vz + fwd.z * a1 * -speed;
    vx = vx + side.x * a0 * -speed;
    vz = vz + side.z * a0 * -speed;
    camRot.x = camRot.x - (a2 * 0.05)
    camRot.y = math.max(-1.5, math.min(1.5, camRot.y - (a3 * 0.05)))
    if rl.IsGamepadButtonDown(1, 15) then rl.CloseWindow() end
    if a5 > 0.5 or rl.IsMouseButtonDown(0) then
      if trigger == false then
        -- 1. Check for Billboard Hits first
        local bIdx, bDist = GetCameraLookAtBillboard(map.things)

        -- 2. Check for Wall/Floor/Ceiling hits
        local wallHit = GetCameraLookAtAny()

        -- 3. Logic: If we hit a billboard and it's CLOSER than the wall, hit the billboard
        if bIdx and (not wallHit or bDist < wallHit.dist) then
          print("HIT BILLBOARD INDEX: " .. bIdx)
          -- Put enemy damage or sprite-flashing logic here!
          rl.PlaySound(ouch)
          table.remove(map.things,bIdx)
          rl.SetSoundVolume(boomStick, 0.7)
          rl.PlaySound(boomStick)

          -- 4. Otherwise, if we hit a wall, place a decal
        elseif wallHit then
          local right = {x = 1, y = 0, z = 0}
          if math.abs(wallHit.normal.y) > 0.9 then
            right = {x = math.sin(camRot.x + math.pi/2), y = 0, z = math.cos(camRot.x + math.pi/2)}
          else
            right = {x = -wallHit.normal.z, y = 0, z = wallHit.normal.x}
          end

          table.insert(bulletHoles, {
            pos = {
              x = wallHit.pos.x + wallHit.normal.x * 0.05,
              y = wallHit.pos.y + wallHit.normal.y * 0.05,
              z = wallHit.pos.z + wallHit.normal.z * 0.05
            },
            normal = wallHit.normal,
            right = right,
            size = 1.5
          })

          rl.SetSoundVolume(boomStick, 0.7)
          rl.PlaySound(boomStick)
        end

        trigger = true
      end
    else
      trigger = false
    end
  end




  local curSecID = GetCurrentSector(camPos.x, camPos.z)
  if not curSecID then return end
  local s1 = map.sectors[curSecID]

  -- 2. Single-Pass Collision Resolution
  -- We look at where we WANT to go and check for the "First Hit"
  local nextX, nextZ = camPos.x + vx, camPos.z + vz
  local hitLine = nil
  local hitNormal = {x = 0, z = 0}
  local minDist = camRadius

  local half = 16.0
  for i = #map.things, 1, -1 do
    local mt = map.things[i]
    if mt.kind == 'cube' then
      local dx = (camPos.x + vx) - mt.x
      local dz = (camPos.z + vz) - mt.z

      if math.abs(dx) < (half + camRadius) and math.abs(dz) < (half + camRadius) then
        local pushX = vx
        local pushZ = vz
        local cubeNextX = mt.x + pushX
        local cubeNextZ = mt.z + pushZ

        local cubeBlocked = false

        -- 1. Check Cube vs Map Walls
        for _, l in ipairs(map.lines) do
          local v1, v2 = map.vertices[l.v1], map.vertices[l.v2]
          if v1 and v2 then
            local isPortal = (l.s1 > 0 and l.s2 and l.s2 > 0)
            if not isPortal then
              local ldx, ldz = v2.x - v1.x, v2.z - v1.z
              local lineLenSq = ldx * ldx + ldz * ldz
              local t = math.max(0, math.min(1, ((cubeNextX - v1.x) * ldx + (cubeNextZ - v1.z) * ldz) / lineLenSq))
              local dist = math.sqrt((cubeNextX - (v1.x + t * ldx))^2 + (cubeNextZ - (v1.z + t * ldz))^2)

              if dist < half then
                cubeBlocked = true
                break
              end
            else
              local cubeBottom = mt.y - half
              local cubeSect = map.sectors[GetCurrentSector(mt.x, mt.z)]
            end
          end
        end

        -- 2. NEW: Check Cube vs Other Cubes
        if not cubeBlocked then
          for j, other in ipairs(map.things) do
            -- Don't check the cube against itself!
            if i ~= j and other.kind == 'cube' then
              local odx = math.abs(cubeNextX - other.x)
              local odz = math.abs(cubeNextZ - other.z)

              -- If the new position overlaps another cube's 32x32 area
              if odx < (half * 2) and odz < (half * 2) then
                cubeBlocked = true
                break
              end
            end
          end
        end

        -- 3. Final Resolution
        if not cubeBlocked then
          mt.x = cubeNextX
          mt.z = cubeNextZ
          something = mt.y
        else
          vx = 0
          vz = 0
        end
      end
    end
  end

  nextX = camPos.x + vx
  nextZ = camPos.z + vz
  for _, l in ipairs(map.lines) do
    repeat -- START DUMMY LOOP (allows use of 'break' as 'continue')
      if l.s1 == curSecID or l.s2 == curSecID then
        local v1, v2 = map.vertices[l.v1], map.vertices[l.v2]
        if v1 and v2 then
          -- Portal Passability
          local isPortal = (l.s1 > 0 and l.s2 and l.s2 > 0)
          if isPortal then
            local otherID = (l.s1 == curSecID) and l.s2 or l.s1
            local s2 = map.sectors[otherID]
            -- If the portal is passable, we skip the collision math for this line
            if s2 and (s2.fH - s1.fH <= stepHeight) and (s2.cH - s1.fH >= 15) then
              break -- Jumps to 'until true', effectively continuing the 'for' loop
            end
          end

          -- Check distance to line segment
          local ldx, ldz = v2.x - v1.x, v2.z - v1.z
          local lineLenSq = ldx * ldx + ldz * ldz
          local t = ((nextX - v1.x) * ldx + (nextZ - v1.z) * ldz) / lineLenSq
          t = math.max(0, math.min(1, t))
          local pOnLineX, pOnLineZ = v1.x + t * ldx, v1.z + t * ldz
          local dist = math.sqrt((nextX - pOnLineX) ^ 2 + (nextZ - pOnLineZ) ^ 2)

          if dist < minDist then
            minDist = dist
            -- Calculate Normal for this specific line
            local mag = math.sqrt(lineLenSq)
            local nx, nz = -ldz / mag, ldx / mag
            -- Flip normal if it faces away from the current position
            if (camPos.x - v1.x) * nx + (camPos.z - v1.z) * nz < 0 then
              nx, nz = -nx, -nz
            end
            hitLine = l
            hitNormal = {x = nx, z = nz}
          end
        end
    end
    until true -- END DUMMY LOOP
  end

  -- 3. The "Smooth Slide" Math
  if hitLine then
    -- 1. Project velocity onto the wall plane (removes the "into wall" component)
    local dot = (vx * hitNormal.x + vz * hitNormal.z)
    if dot < 0 then
      vx = vx - (hitNormal.x * dot)
      vz = vz - (hitNormal.z * dot)
    end

    -- 2. Correct current position ONLY if we are actually penetrating the wall's radius
    -- Use a very small epsilon to prevent floating point jitter
    local currentDistToWall = GetDistToLine(camPos.x, camPos.z, hitLine)
    if currentDistToWall < camRadius then
      local overlap = camRadius - currentDistToWall
      camPos.x = camPos.x + hitNormal.x * (overlap + 0.001)
      camPos.z = camPos.z + hitNormal.z * (overlap + 0.001)
    end
  end

  -- 4. Apply final smoothed velocity
  camPos.x = camPos.x + vx
  camPos.z = camPos.z + vz

  -- 5. Final Height & Camera Update
  local finalSec = GetCurrentSector(camPos.x, camPos.z)
  if finalSec then
    local targetY = map.sectors[finalSec].fH + 32
    if targetY> camPos.y then
      camPos.y = camPos.y + (targetY - camPos.y) * 0.2
    else-- falling
      camPos.y = camPos.y - 10
    end
  end

  camera.position = rl.new("Vector3", camPos.x, camPos.y, camPos.z)
  camera.target = rl.new("Vector3",
    camPos.x + math.sin(camRot.x)*math.cos(camRot.y),
    camPos.y + math.sin(camRot.y),
    camPos.z + math.cos(camRot.x)*math.cos(camRot.y))
end

-- Add this helper function above FpsControl to keep the code clean
function GetDistToLine(px, pz, l)
  local v1, v2 = map.vertices[l.v1], map.vertices[l.v2]
  local ldx, ldz = v2.x - v1.x, v2.z - v1.z
  local lineLenSq = ldx*ldx + ldz*ldz
  local t = math.max(0, math.min(1, ((px - v1.x) * ldx + (pz - v1.z) * ldz) / lineLenSq))
  return math.sqrt((px - (v1.x + t * ldx))^2 + (pz - (v1.z + t * ldz))^2)
end

camera = rl.new("Camera3D")
camera.up = rl.new("Vector3", 0, 1, 0)
camera.fovy = 60.0
camera.projection = rl.CAMERA_PERSPECTIVE
camPos = {x = 0, y = 48, z = 0}
camRot = {x = 0, y = 0}


rl.InitWindow(1366, 768, "Raylib-Lua Game")
rl.SetTargetFPS(60)
local mapFile = arg[2] or "room.lua"
print("Attempting to load map: " .. mapFile)
_G.thingModel = rl.LoadModel("cube.obj")
local bHole = rl.LoadTexture("bHole.png")
for _, name in ipairs(texList) do
  local path = textures[name]
  if path then
    local t = rl.LoadTexture(path)
    rl.SetTextureFilter(t, rl.TEXTURE_FILTER_POINT)
    rl.SetTextureWrap(t, rl.TEXTURE_WRAP_REPEAT)
    loaded[name] = t
  end
end

if not loaded[texList[1]] then
  local img = rl.GenImageChecked(64, 64, 32, 32, rl.MAGENTA, rl.BLACK)
  loaded["DEFAULT"] = rl.LoadTextureFromImage(img)
  rl.UnloadImage(img)
end
LoadMap(mapFile)
-- handle map.things

setInterval(1, function()
  local h = math.random(0,16)
  --Set(19, h, h+64)
end
)
rl.DisableCursor()


while not rl.WindowShouldClose() do
  updateTimers(rl.GetFrameTime())
  FpsControl()
  rl.BeginDrawing()
  rl.ClearBackground(rl.SKYBLUE)
  rl.BeginMode3D(camera)

  DrawWalls()
  DrawFloorsCeilings()
  DrawThings()
  rl.rlSetTexture(bHole.id)
  for _, hole in ipairs(bulletHoles) do
    -- Calculate "Up" vector relative to the surface
    -- Cross product of Normal and Right
    local up = {
      x = (hole.normal.y * hole.right.z) - (hole.normal.z * hole.right.y),
      y = (hole.normal.z * hole.right.x) - (hole.normal.x * hole.right.z),
      z = (hole.normal.x * hole.right.y) - (hole.normal.y * hole.right.x)
    }

    local s = hole.size * 0.5
    rl.rlBegin(rl.RL_QUADS)
    rl.rlColor4ub(255, 255, 255, 255)

    -- Four corners of the decal projected onto the surface
    -- Bottom Left
    rl.rlTexCoord2f(0, 0)
    rl.rlVertex3f(hole.pos.x - hole.right.x*s - up.x*s, hole.pos.y - hole.right.y*s - up.y*s, hole.pos.z - hole.right.z*s - up.z*s)
    -- Bottom Right
    rl.rlTexCoord2f(1, 0)
    rl.rlVertex3f(hole.pos.x + hole.right.x*s - up.x*s, hole.pos.y + hole.right.y*s - up.y*s, hole.pos.z + hole.right.z*s - up.z*s)
    -- Top Right
    rl.rlTexCoord2f(1, 1)
    rl.rlVertex3f(hole.pos.x + hole.right.x*s + up.x*s, hole.pos.y + hole.right.y*s + up.y*s, hole.pos.z + hole.right.z*s + up.z*s)
    -- Top Left
    rl.rlTexCoord2f(0, 1)
    rl.rlVertex3f(hole.pos.x - hole.right.x*s + up.x*s, hole.pos.y - hole.right.y*s + up.y*s, hole.pos.z - hole.right.z*s + up.z*s)

    rl.rlEnd()
  end
  --rl.rlSetTexture(0)

  rl.EndMode3D()
  -- 2D Crosshair
  local cx, cy = rl.GetScreenWidth()/2, rl.GetScreenHeight()/2
  rl.DrawCircle(cx, cy, 5, rl.GREEN)
  rl.DrawLine(cx - 15, cy, cx + 15, cy, rl.GREEN)
  rl.DrawLine(cx, cy - 15, cx, cy + 15, rl.GREEN)
  --debug text
  rl.DrawRectangle(10, 10, 280, 200, {0,0,0,150})
  rl.DrawText("current sector: " .. tostring(GetCurrentSector(camPos.x,camPos.z)), 20, 20, 20, rl.WHITE)
  rl.DrawText("something: " .. tostring(something), 20, 50, 20, rl.WHITE)
  rl.EndDrawing()
end

rl.CloseAudioDevice()
rl.CloseWindow()
