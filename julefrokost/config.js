// Udfyld med værdierne fra Supabase → Project Settings → API.
// "anon"/"publishable"-nøglen er beregnet til at ligge offentligt i browseren –
// databasen er låst ned, så den kun kan bruges til at se ledige retter og vælge én.
// Brug ALDRIG "service_role"/"secret"-nøglen her.
window.JF_CONFIG = {
  SUPABASE_URL: "https://wsjdewfdkqscmzdcxeke.supabase.co",
  SUPABASE_ANON_KEY: "sb_publishable_7B-L5TIWKOAd28rZr9JIlA_i1foavBw"
};
