# My Profile naam Firebase mein — asaan guide

Abdul, ye sirf **ek dafa** Firebase Console mein karna hai.
Us ke baad app khud naam bhejti rahegi, code nahi chahiye.

## Kya save hota hai

User My Profile mein naam likhe to Firestore mein ye banta hai:

```
profile_users/{deviceId}
  currentName: "Ali"
  deviceModel: "TECNO CK6n"
  updatedAt: <time>
  name_history/{autoId}
    name: "Ali"
    deviceModel: "TECNO CK6n"
    createdAt: <time>
```

Naam badle to `currentName` naya ho jata hai aur
`name_history` mein ek aur record jud jata hai. Purana naam
kabhi delete nahi hota, record rehta hai.

Sirf naam, mobile model aur time jata hai. Email, number,
location ya watch history nahi jati.

## Ek dafa Console mein ye karo

1. Firebase Console kholo, apna project chuno.
2. Left side **Build → Firestore Database** par jao.
3. **Create database** dabao. Location jo qareeb ho wo chuno
   (baad mein location nahi badalti). **Production mode** chuno.
4. Database ban jaye to upar **Rules** tab kholo.
5. Wahan jo likha hai wo mita kar neeche walay rules paste
   karo, phir **Publish** dabao.

## Rules (copy-paste)

```
rules_version = '2';
service cloud.firestore {
  match /databases/{database}/documents {

    // App sirf naam + model + time likh sakti hai.
    // Koi user dusron ka data parh nahi sakta, delete nahi kar sakta.
    match /profile_users/{deviceId} {
      allow create, update: if
        request.resource.data.keys().hasOnly(
          ['currentName', 'deviceModel', 'updatedAt'])
        && request.resource.data.currentName is string
        && request.resource.data.currentName.size() > 0
        && request.resource.data.currentName.size() <= 30
        && request.resource.data.deviceModel is string
        && request.resource.data.deviceModel.size() <= 60;
      allow read, delete: if false;

      match /name_history/{recordId} {
        allow create: if
          request.resource.data.keys().hasOnly(
            ['name', 'deviceModel', 'createdAt'])
          && request.resource.data.name is string
          && request.resource.data.name.size() > 0
          && request.resource.data.name.size() <= 30
          && request.resource.data.deviceModel is string
          && request.resource.data.deviceModel.size() <= 60;
        allow read, update, delete: if false;
      }
    }

    // Baqi sab band.
    match /{document=**} {
      allow read, write: if false;
    }
  }
}
```

## Check kaise karo

1. Naya build phone par lagao.
2. My Profile mein naam likh kar save karo.
3. Console mein Firestore Database → Data tab kholo.
4. `profile_users` collection mein ek document ayega:
   `currentName` aur `deviceModel` ke sath. Us ke andar
   `name_history` mein record hoga.
5. Naam badal kar phir save karo: `currentName` badal jayega
   aur history mein dusra record jud jayega, pehla waisa hi
   rahega.

## Agar naam na aye to wajah

- Firestore Database abhi bana hi nahi, ya rules Publish nahi
  hue: app ka write reject ho jata hai. App phir bhi chalti
  hai, naam phone par save rehta hai. Upar walay steps ke
  baad naam dobara save karo, phir ajayega.
- Phone offline ho: Firestore khud queue kar leta hai, net
  ate hi bhej deta hai.
