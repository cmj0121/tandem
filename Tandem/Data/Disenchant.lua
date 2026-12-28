local _, ns = ...

-- What disenchanting gear yields in the classic era (1.12): DisenchantData[quality][classID] lists the item level
-- brackets, lowest first, as { lowest item level, { material item ID, chance, min count, max count }, ... }; a bracket
-- runs up to the next one's lowest item level, the last has no upper end. Quality 2 uncommon, 3 rare, 4 epic; class 2
-- weapon, 4 armour. Materials, chances and brackets were checked against the CMaNGOS 1.12.1 database and the Warcraft
-- Wiki's "Disenchanting tables"; where they differ (Greater Eternal Essence from item level 61, Nexus Crystal from
-- rares below 66) the wiki's numbers are used.
local STRANGE, SOUL, VISION, DREAM, ILLUSION = 10940, 11083, 11137, 11176, 16204
local LESSER_MAGIC, GREATER_MAGIC, LESSER_ASTRAL, GREATER_ASTRAL = 10938, 10939, 10998, 11082
local LESSER_MYSTIC, GREATER_MYSTIC, LESSER_NETHER, GREATER_NETHER = 11134, 11135, 11174, 11175
local LESSER_ETERNAL, GREATER_ETERNAL = 16202, 16203
local SMALL_GLIMMERING, LARGE_GLIMMERING, SMALL_GLOWING, LARGE_GLOWING = 10978, 11084, 11138, 11139
local SMALL_RADIANT, LARGE_RADIANT, SMALL_BRILLIANT, LARGE_BRILLIANT = 11177, 11178, 14343, 14344
local NEXUS = 20725

local rare = {
    { 1, { SMALL_GLIMMERING, 1, 1, 1 } },
    { 26, { LARGE_GLIMMERING, 1, 1, 1 } },
    { 31, { SMALL_GLOWING, 1, 1, 1 } },
    { 36, { LARGE_GLOWING, 1, 1, 1 } },
    { 41, { SMALL_RADIANT, 1, 1, 1 } },
    { 46, { LARGE_RADIANT, 1, 1, 1 } },
    { 51, { SMALL_BRILLIANT, 1, 1, 1 } },
    { 56, { LARGE_BRILLIANT, 0.995, 1, 1 }, { NEXUS, 0.005, 1, 1 } },
}

local epic = {
    { 40, { SMALL_RADIANT, 1, 2, 4 } },
    { 46, { LARGE_RADIANT, 1, 2, 4 } },
    { 51, { SMALL_BRILLIANT, 1, 2, 4 } },
    { 56, { NEXUS, 1, 1, 1 } },
    { 61, { NEXUS, 1, 1, 2 } },
}

ns.DisenchantData = {
    [2] = {
        [2] = {
            { 5, { STRANGE, 0.2, 1, 2 }, { LESSER_MAGIC, 0.8, 1, 2 } },
            { 16, { STRANGE, 0.2, 2, 3 }, { GREATER_MAGIC, 0.75, 1, 2 }, { SMALL_GLIMMERING, 0.05, 1, 1 } },
            { 21, { STRANGE, 0.15, 4, 6 }, { LESSER_ASTRAL, 0.75, 1, 2 }, { SMALL_GLIMMERING, 0.1, 1, 1 } },
            { 26, { SOUL, 0.2, 1, 2 }, { GREATER_ASTRAL, 0.75, 1, 2 }, { LARGE_GLIMMERING, 0.05, 1, 1 } },
            { 31, { SOUL, 0.2, 2, 5 }, { LESSER_MYSTIC, 0.75, 1, 2 }, { SMALL_GLOWING, 0.05, 1, 1 } },
            { 36, { VISION, 0.2, 1, 2 }, { GREATER_MYSTIC, 0.75, 1, 2 }, { LARGE_GLOWING, 0.05, 1, 1 } },
            { 41, { VISION, 0.2, 2, 5 }, { LESSER_NETHER, 0.75, 1, 2 }, { SMALL_RADIANT, 0.05, 1, 1 } },
            { 46, { DREAM, 0.2, 1, 2 }, { GREATER_NETHER, 0.75, 1, 2 }, { LARGE_RADIANT, 0.05, 1, 1 } },
            { 51, { DREAM, 0.22, 2, 5 }, { LESSER_ETERNAL, 0.75, 1, 2 }, { SMALL_BRILLIANT, 0.03, 1, 1 } },
            { 56, { ILLUSION, 0.22, 1, 2 }, { GREATER_ETERNAL, 0.75, 1, 2 }, { LARGE_BRILLIANT, 0.03, 1, 1 } },
            { 61, { ILLUSION, 0.22, 2, 5 }, { GREATER_ETERNAL, 0.75, 2, 3 }, { LARGE_BRILLIANT, 0.03, 1, 1 } },
        },
        [4] = {
            { 5, { STRANGE, 0.8, 1, 2 }, { LESSER_MAGIC, 0.2, 1, 2 } },
            { 16, { STRANGE, 0.75, 2, 3 }, { GREATER_MAGIC, 0.2, 1, 2 }, { SMALL_GLIMMERING, 0.05, 1, 1 } },
            { 21, { STRANGE, 0.75, 4, 6 }, { LESSER_ASTRAL, 0.15, 1, 2 }, { SMALL_GLIMMERING, 0.1, 1, 1 } },
            { 26, { SOUL, 0.75, 1, 2 }, { GREATER_ASTRAL, 0.2, 1, 2 }, { LARGE_GLIMMERING, 0.05, 1, 1 } },
            { 31, { SOUL, 0.75, 2, 5 }, { LESSER_MYSTIC, 0.2, 1, 2 }, { SMALL_GLOWING, 0.05, 1, 1 } },
            { 36, { VISION, 0.75, 1, 2 }, { GREATER_MYSTIC, 0.2, 1, 2 }, { LARGE_GLOWING, 0.05, 1, 1 } },
            { 41, { VISION, 0.75, 2, 5 }, { LESSER_NETHER, 0.2, 1, 2 }, { SMALL_RADIANT, 0.05, 1, 1 } },
            { 46, { DREAM, 0.75, 1, 2 }, { GREATER_NETHER, 0.2, 1, 2 }, { LARGE_RADIANT, 0.05, 1, 1 } },
            { 51, { DREAM, 0.75, 2, 5 }, { LESSER_ETERNAL, 0.2, 1, 2 }, { SMALL_BRILLIANT, 0.05, 1, 1 } },
            { 56, { ILLUSION, 0.75, 1, 2 }, { GREATER_ETERNAL, 0.2, 1, 2 }, { LARGE_BRILLIANT, 0.05, 1, 1 } },
            { 61, { ILLUSION, 0.75, 2, 5 }, { GREATER_ETERNAL, 0.2, 2, 3 }, { LARGE_BRILLIANT, 0.05, 1, 1 } },
        },
    },
    [3] = { [2] = rare, [4] = rare },
    [4] = { [2] = epic, [4] = epic },
}
