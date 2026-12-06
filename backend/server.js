// FormFlow backend: tiny REST API. Version is baked in at build time (GIT_SHA build arg).
const express = require('express');
const { Pool } = require('pg');

const VERSION = process.env.GIT_SHA || 'dev';
const BUILT_AT = process.env.BUILD_TIME || 'unknown';

const pool = new Pool({
  host: process.env.DB_HOST || 'db',
  port: 5432,
  database: process.env.DB_NAME || 'formflow',
  user: process.env.DB_USER || 'formflow',
  password: process.env.DB_PASSWORD,          // injected at runtime, never baked into the image
  connectionTimeoutMillis: 3000,
});

const app = express();
app.use(express.json());

// Which exact build is running?
app.get('/api/version', (req, res) =>
  res.json({ service: 'backend', version: VERSION, built_at: BUILT_AT }));

// Real health check: proves the backend can reach the database (used as the deploy gate).
app.get('/api/health', async (req, res) => {
  try {
    await pool.query('SELECT 1');
    res.json({ status: 'ok', db: 'up', version: VERSION });
  } catch (err) {
    res.status(503).json({ status: 'error', db: 'down', version: VERSION });
  }
});

app.get('/api/forms', async (req, res) => {
  try {
    const { rows } = await pool.query('SELECT id, name, created_at FROM forms ORDER BY id DESC LIMIT 50');
    res.json(rows);
  } catch (err) {
    res.status(500).json({ error: 'database error' });
  }
});

app.post('/api/forms', async (req, res) => {
  const name = typeof req.body.name === 'string' ? req.body.name.trim() : '';
  if (name.length < 1 || name.length > 100) return res.status(400).json({ error: 'name must be 1-100 characters' });
  try {
    const { rows } = await pool.query('INSERT INTO forms (name) VALUES ($1) RETURNING id, name, created_at', [name]);
    res.status(201).json(rows[0]);
  } catch (err) {
    res.status(500).json({ error: 'database error' });
  }
});

async function initDb(retries = 20) {
  for (let i = 1; i <= retries; i++) {
    try {
      await pool.query(`CREATE TABLE IF NOT EXISTS forms (
        id SERIAL PRIMARY KEY,
        name TEXT NOT NULL,
        created_at TIMESTAMPTZ NOT NULL DEFAULT now())`);
      console.log('database ready');
      return;
    } catch (err) {
      console.log(`database not ready (${i}/${retries}): ${err.message}`);
      await new Promise((r) => setTimeout(r, 3000));
    }
  }
  console.error('database never became ready - exiting so the container restarts');
  process.exit(1);
}

app.listen(3000, '0.0.0.0', () => console.log(`backend ${VERSION} listening on 3000`));
initDb();
