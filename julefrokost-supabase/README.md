# Julefrokost-dysten → joinswole.com/julefrokost

## 1. Supabase (5 min)
1. Opret et nyt projekt, eller brug et eksisterende. Alt hedder `jf_…`, så det ikke støder sammen med andet.
2. **SQL Editor → New query** → indsæt hele `supabase/schema.sql` → **Run**.
3. Resultatet nederst er din **admin-nøgle**. Gem den.
4. Ret åbningstidspunktet, hvis det ikke skal være fredag 4/12 kl. 12:00. Det kan også gøres fra admin-siden.
   ```sql
   update jf_settings set opens_at = '2026-12-04 12:00:00+01';
   ```
5. **Project Settings → API**: kopiér *Project URL* og *anon / publishable key* ind i `julefrokost/config.js`.

## 2. GitHub
Læg mappen `julefrokost/` i dit repo, der hvor de statiske filer serveres fra:
- GitHub Pages / ren HTML: i roden af repoet
- Vite/Next/Astro o.l.: i `public/`

Commit og push. Så ligger siden på **joinswole.com/julefrokost/**, og admin-siden på **joinswole.com/julefrokost/admin.html**.

## Sådan er den sikret
- Deltagerne kan kun se retternes navne og om de er *taget*. Tabellen med navne kan ikke læses med anon-nøglen.
- Valg sker i databasen (`jf_claim`), som tjekker serverens ur. Man kan altså ikke snyde ved at ændre uret på sin egen computer.
- Når mange klikker samtidig, vinder kun én (testet med 20 samtidige klik).
- Hver person kan kun vælge én ret (pr. browser og pr. navn).
- Admin-siden kræver admin-nøglen. Der kan du se alle valg, flytte åbningstidspunktet og frigive en ret.

## Nulstil til næste år
```sql
delete from jf_claims; update jf_dishes set taken = false;
```
