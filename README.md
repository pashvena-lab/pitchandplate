# Pitch & Plate

Live cricket scoring, YouTube streaming with score overlay, club pages, sponsors and food partners for Irish cricket clubs.

- **Live app:** https://pitchandplate.netlify.app
- **Hosting:** Netlify (deploys automatically from the `main` branch)
- **Database & logins:** Supabase project `pitchandplate`

## Files
| File | What it is |
|---|---|
| `index.html` | The whole app (scoring, watch, clubs, food, admin) |
| `sw.js`, `manifest.webmanifest`, `icon-*.png` | Install-to-home-screen support |
| `sql/` | Database scripts, in the order they were run in Supabase |

## Useful links
- Overlay for PRISM / Moblin web widget: `https://pitchandplate.netlify.app/?mode=overlay&club=<club id>`
- Camera page with score: `https://pitchandplate.netlify.app/?mode=camera&club=<club id>`
- Each club copies its own links from **▾ menu → Copy overlay link / Copy camera link**.

Never commit the Supabase secret / service_role key or the database password. The publishable key in `index.html` is meant to be public.
