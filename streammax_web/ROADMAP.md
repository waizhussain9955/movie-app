# StreamMax Website — Roadmap

Shuruaat: 2026-12-27. Kaam sirf testing-app repo ke `streammax_web/` folder mein hoga.
Mobile app (`streammax_app/`), TV app (`streammax_tv/`) aur live site 9771.help (movie-app)
ko haath nahi lagega. Ready honay par Abdul ke kehne se live site par jayega.

Design reference: Abdul ki di hui UI image (black/red, top header, left sidebar,
hero banner, landscape cards wali rows). Us mein jo cheezein hamare app mein nahi hain
(Live TV, Kids, Go Premium, login/profile) wo nahi rakhi gayi; un ki jagah app wala
asal content hai: Hindi Movies, Korean Drama, Cartoon, Pakistani Dramas, My List,
Watch History aur Download App.

## Phase 1 — UI + Home (ho gaya, 2026-12-27)

- [x] Reference jaisi UI: top header (logo, nav, search), left sidebar, hero slider
- [x] Hero: featured movie, Watch Now, Add to List, arrows, dots, auto-slide
- [x] Rows: Trending Now, TV Shows, Hindi Movies, Recently Added, Korean Drama,
      Cartoon, Top Rated, Action & Thriller, Pakistani Dramas (app wale hi sections)
- [x] Cards: landscape poster, naam, rating, saal, HD tag, play button
- [x] App banner aur footer (Guide, FAQ, Terms, Privacy links)
- [x] Mobile responsive: sidebar ki jagah neeche bottom nav

## Phase 2 — Pages aur Search (ho gaya, 2026-12-27)

- [x] Movies, TV Shows, Hindi, Korean Drama, Cartoon, Trending ke alag pages (See All)
- [x] Load More se aur content
- [x] Live search (movie + series dono)
- [x] My List aur Watch History (browser mein save, account nahi)

## Phase 3 — Details aur Player (ho gaya, 2026-12-27)

- [x] Details: kahani, rating, genres, cast, More Like This
- [x] Series ke seasons aur episodes select
- [x] Player: Server 1 HD, Server 2 HD, Server 3 HD, HD Hindi (app wale hi servers)
- [x] History mein auto save jab video chale

## Phase 4 — Test aur polish (Abdul ke test ke baad)

- [ ] Abdul ka phone aur computer par test, jo masla aye wo fix
- [ ] Har server ka browser test: full movie chalti hai, Hindi audio, rukti to nahi
- [x] Backend Phase 5 (2026-12-29): website bhi wahi `servers.json` parhti hai jo mobile + TV parhte hain; English Server 1-5 pehle, HD Hindi Server 1-5 sab se last (sirf jab Hindi available confirm ho), real naam chhupe, defaults + 7-day cache offline ke liye
- [x] Website audit fix (2027-01-02, Abdul test baqi): hero sirf released titles + fallback (loading par nahi atkta), manual slots 1-10, slot/named duplicate server ek dafa, Hindi/English server apni language group mein hi, player auto-switch/reload nahi (manual server hi chalta hai), back par player band, My List/History corrupt data guard, search low-vote titles bhi, mobile/tablet overflow fix, Worker sirf 9771.help par warna fallback config
- [ ] Speed: images lazy load, page tez khule
- [ ] SEO: title, description, sitemap mein website ka page

## Phase 5 — Launch (Abdul ke kehne par)

- [ ] streammax_web ko movie-app (9771.help) par le jana
- [ ] Download website par "Coming Soon" hata kar "Watch Now" button
- [ ] Live site khol kar khud test, phir Abdul ko batana

## Phase 6 — Baad mein

- [ ] Continue Watching resume (jahan chora tha wahin se)
- [ ] Search History (delete / clear all), TV app jaisi
- [ ] PWA: phone par install honay wali website
- [ ] Yahi web code Samsung (Tizen) aur LG (webOS) TV app ke liye package karna
- [ ] Ads ka faisla Abdul karega, abhi website bina ads ke hai
