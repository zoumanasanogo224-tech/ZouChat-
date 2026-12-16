# ZouChat : étude sur le chiffrement de bout en bout (E2E)

## Où on en est
Aujourd'hui, les messages sont protégés pendant le transport (HTTPS) et au repos par Supabase, mais le serveur peut les lire. C'est ce qui permet la recherche, la modération (Guardian), les aperçus dans les notifications et la restauration sur un nouvel appareil. Les appels audio/vidéo sont déjà chiffrés de bout en bout par WebRTC.

## Ce que changerait le E2E
Seuls l'expéditeur et le destinataire pourraient lire un message. Ni Supabase, ni nous, ni un pirate qui volerait la base ne verrait le texte.

## Proposition technique (étape 1 : discussions à deux, texte)
- Chaque appareil crée une paire de clés ECDH P-256 avec WebCrypto. La clé privée reste sur l'appareil (non exportable, stockée dans IndexedDB). La clé publique est publiée dans `profiles`.
- Pour écrire à un contact, on calcule un secret partagé (ECDH), on en dérive une clé AES-GCM (HKDF), et chaque message est chiffré avec un IV aléatoire. Le serveur ne stocke que `{v:1, iv, ct}`.
- Vérification d'identité : un « code de sécurité » comparable (empreinte des deux clés publiques) pour détecter un serveur malveillant.
- Pas de `crypto` nouvelle à inventer : uniquement WebCrypto standard. Pour une sécurité éprouvée à grande échelle (ratchet, forward secrecy), l'idéal reste le protocole Signal (libsignal), plus lourd à intégrer.

## Les vrais obstacles
1. **Plusieurs appareils** : une clé privée non exportable vit sur un seul appareil. Un second appareil ne pourrait pas lire l'historique. Il faut soit des clés par appareil (chaque message chiffré pour chaque appareil), soit une sauvegarde chiffrée par mot de passe.
2. **Perte du téléphone / réinstallation** : l'historique chiffré devient illisible sans sauvegarde. C'est le compromis normal du E2E.
3. **Groupes** : il faut distribuer une clé de groupe (sender keys) et la renouveler quand quelqu'un entre ou part. Étape 2, nettement plus complexe.
4. **Fonctions qui lisent le contenu côté serveur** : la recherche dans les discussions, le transfert, les aperçus de notifications push et la modération automatique (Guardian) ne pourraient plus fonctionner sur les messages chiffrés. La recherche passerait en local (sur l'appareil) ; Guardian ne pourrait agir que sur les signalements envoyés volontairement par un utilisateur.
5. **Messages éphémères et médias** : les fichiers doivent être chiffrés avant envoi, avec une clé placée dans le message.
6. **Cache hors ligne** : aujourd'hui le cache local (`zc.m.*`) est en clair dans le stockage du navigateur. Pour que le E2E ait un sens sur l'appareil, il faudrait le chiffrer avec une clé liée au verrouillage de l'app.
7. **Conformité et modération** : retirer au serveur la capacité de lire les messages limite la lutte contre les abus ; à décider consciemment.

## Recommandation
Ne pas l'activer d'un coup. Ordre conseillé :
1. Garder le verrouillage et les messages éphémères (livrés dans ce lot).
2. Étape 1 : E2E optionnel « discussion secrète » à deux, texte uniquement, un appareil par compte, avec code de sécurité. Les discussions normales restent comme aujourd'hui.
3. Étape 2 : médias, puis sauvegarde chiffrée et multi-appareils.
4. Étape 3 : groupes.

## Limites honnêtes du verrouillage livré
Le code PIN et l'empreinte protègent l'accès à l'interface de l'app contre quelqu'un qui prend ton téléphone ouvert. Ils ne chiffrent pas les données stockées sur l'appareil : quelqu'un qui contrôle tout l'appareil (root, extraction de fichiers) pourrait lire le cache local.
