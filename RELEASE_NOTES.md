# v2.0.56

### 한국어
- 플레이어 툴팁의 종족명을 숨길 수 있는 설정을 추가했습니다.
- 제조법 아이템 링크 툴팁에 만들어지는 아이템의 경매장 시세가 나오던 문제를 수정했습니다. 이제 제조법 자체의 시세가 나옵니다.
- 아이템 툴팁의 상점 판매가 줄이 잠깐 사라지거나, 귀속 장비에 "등록된 매물 없음" 줄이 잠깐 나타났다 사라지던 문제를 수정했습니다.
- 월드 드롭 아이템의 획득처에 오닉시아·라그나로스 같은 공격대 보스가 나오던 문제를 수정했습니다. 이제 "월드 드랍"으로 나옵니다.
- 아이템·주문·퀘스트 툴팁의 EzWoW 줄을 새로 만들었습니다. 가방·단축바 툴팁이 계속 다시 채워져도 줄이 깜빡이거나 자리를 바꾸지 않고, Shift는 EzWoW 줄만 다시 그립니다.
- 늦게 오는 정보(아이템 정보, NPC 이름, 던전 수집률)는 "불러오는 중..." 자리에 바로 채워집니다. 마우스를 다시 올리지 않아도 됩니다.
- "아이템 정보 검색 중"이 잠깐 나오거나 아이템 정보가 잠깐 없어져도 EzWoW 줄과 경매장 시세 줄이 그대로 있습니다.
- 획득처·이름을 미리 만들어 둔 표에서 찾아, 처음 띄우는 툴팁에서도 끊기지 않습니다.
- 캐릭터·NPC 툴팁의 대상·이동 속도·시전·위협 줄은 처음 내용이 생길 때 한 번 나타나고, 툴팁이 떠 있는 동안 사라지지 않습니다. 내용이 없어지면 "-"로 남아 툴팁이 줄었다 늘었다 하지 않습니다.
- 다른 플레이어의 특성·아이템 레벨이 "..." 자리에 바로 채워지고, 답이 오지 않으면 3초 뒤 "-"로 바뀝니다. 살펴보기 요청은 한 번에 하나씩 보내고, 전투가 끝나면 열려 있는 툴팁을 바로 채웁니다.
- 특성을 읽지 못해 짐작한 전문화에는 "(추정)"이 붙습니다. 태세·변신 형태로 짐작하거나 마법사를 냉기, 흑마법사를 고통으로 정해 버리던 문제를 고쳤습니다.
- 버프 시전자를 버프가 바뀔 때마다 모든 버프를 다시 살피지 않고 알아내, 전투 중 끊김이 줄었습니다.
- 툴팁 아래 생명력 막대가 생명력이 바뀔 때마다 대상을 다시 찾지 않습니다.
- 마우스 따라가기 툴팁(게임의 행동 단추·유닛 창 포함)이 화면 끝에서도 마우스 밑에 오지 않습니다.
- 몬스터·캐릭터·물체에서 마우스를 떼면 툴팁이 서서히 사라지지 않고 바로 사라집니다. 대상의 외곽선과 툴팁의 3D 모델도 함께 바로 사라집니다. 설정 "서서히 사라지기"를 켜면 예전처럼 사라집니다.
- 비교 툴팁이 "아이템 정보 검색 중"에 멈춰 있던 문제와, 툴팁 글줄이 서로 겹쳐 보이던 문제를 수정했습니다.
- 툴팁이 투명한 동안(표시 지연을 기다릴 때 등) 3D 모델만 화면에 남아 마우스를 따라다니던 문제를 수정했습니다.
- 드롭 목록처럼 긴 EzWoW 줄은 툴팁을 넓히지 않고 다음 줄로 이어집니다. 두 줄을 넘으면 "… Shift 더보기"가 붙고, Shift를 누르면 모두 나옵니다.
- 3D 모델이 나오는 몬스터·캐릭터 툴팁이 모델 폭만큼 오른쪽으로 넓게 나오던 문제를 수정했습니다.
- 마법부여 같은 제조법 주문 툴팁에 제작 비용 줄이 나옵니다(EzWoW - Profession Recipes가 있을 때).
- 마우스 따라가기 툴팁이 마우스를 살짝만 움직여도 마우스 반대쪽으로 튀던 문제를 수정했습니다.
- 게임에서 새로 확인한 데이터(이름 정보)를 반영했습니다.

### English
- Added a setting to hide the race name in player tooltips.
- Fixed recipe item link tooltips showing the auction price of the crafted item instead of the recipe.
- Fixed the vendor sell price row briefly disappearing from item tooltips, and the "No active listings" row briefly showing on soulbound gear.
- Fixed world drop items listing raid bosses such as Onyxia or Ragnaros as their source. They now show as World Drop.
- Rebuilt the EzWoW rows on item, spell and quest tooltips: they no longer flicker or swap places while bag and action bar tooltips refresh, and Shift redraws only the EzWoW rows.
- Late information (item data, NPC names, dungeon collection) fills its "Loading..." row in place, without hovering again.
- The EzWoW rows and the auction price row stay put while the game briefly shows "Retrieving item information" or loses item data.
- Sources and names are looked up in tables prepared in advance, so the first tooltip no longer stutters.
- Target, movement speed, cast and threat rows on character and NPC tooltips appear once when they first have something to show and then stay while the tooltip is up, showing "-" when it is gone, so the tooltip no longer shrinks and grows.
- Other players' talents and item level fill their "..." place as soon as they arrive and show "-" after 3 seconds without an answer. Inspect requests go out one at a time, and an open tooltip is filled right after combat.
- A specialization that is only guessed is marked "(guess)". Guesses from stances or forms, and mages shown as Frost or warlocks as Affliction by default, are fixed.
- The aura caster is found without rereading every aura on each aura change, which reduces stutter in combat.
- The health bar under tooltips no longer looks the unit up again on every health change.
- Follow-cursor tooltips (including the game's action buttons and unit frames) no longer end up under the cursor at the screen edge.
- Tooltips of monsters, characters and objects now vanish at once when the mouse leaves them instead of fading, together with the unit's outline and the tooltip's 3D model. Turn on "Fade out smoothly" in the settings for the old fade.
- Fixed comparison tooltips getting stuck on "Retrieving item information", and tooltip lines overlapping each other.
- Fixed the 3D model staying on screen and following the mouse while its tooltip was invisible (for example during the show delay).
- Long EzWoW rows such as drop lists continue on the next line instead of widening the tooltip. Past two lines they end with "… Shift: more", and holding Shift shows all of it.
- Fixed tooltips with a 3D model (monsters, characters) being too wide on the right by the model's width.
- Recipe spell tooltips such as enchants show the craft cost row (with EzWoW - Profession Recipes).
- Fixed follow-cursor tooltips jumping to the other side of the cursor when the mouse moved slightly.
- Added newly confirmed data from the game (names).
