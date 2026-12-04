CREATE TABLE IF NOT EXISTS decal_images (
    hash VARCHAR(24) PRIMARY KEY,
    citizenid VARCHAR(50),
    mime VARCHAR(20),
    data MEDIUMTEXT,
    thumb TEXT,
    approved TINYINT DEFAULT 1,
    created TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS decal_stickers (
    plate VARCHAR(12) PRIMARY KEY,
    citizenid VARCHAR(50),
    data MEDIUMTEXT,
    ver INT DEFAULT 1,
    model INT
);

CREATE TABLE IF NOT EXISTS decal_bans (
    citizenid VARCHAR(50) PRIMARY KEY,
    reason VARCHAR(200),
    created TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
