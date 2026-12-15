/* Original d20-inspired test content. Document-level Acrobat-style JavaScript. */
var wfDoc = this;
function wfNumber(name) {
    var n = Number(wfDoc.getField(name).value);
    return isFinite(n) ? n : 0;
}
function wfMod(name) { return Math.floor((wfNumber(name) - 10) / 2); }
function wfSigned(n) { return n >= 0 ? '+' + n : String(n); }
function wfProficiency() { return 2 + Math.floor((wfNumber('Level') - 1) / 4); }
function wfStat(name) {
    if (name.slice(-3) === 'Mod') return wfSigned(wfMod(name.slice(0, -3)));
    switch (name) {
    case 'Proficiency': return wfSigned(wfProficiency());
    case 'ArmorClass': return wfNumber('ArmorBase') + wfMod('DEX') + (wfDoc.getField('Shield').value !== 'Off' ? 2 : 0);
    case 'HitPointMax': return Math.max(1, wfNumber('Level') * Math.max(1, wfNumber('HPBase') + wfMod('CON')));
    case 'Initiative': return wfSigned(wfMod('DEX'));
    case 'AttackBonus':
        var ability = {Strength:'STR', Dexterity:'DEX', Intelligence:'INT'}[wfDoc.getField('AttackAbility').value] || 'STR';
        return wfSigned(wfMod(ability) + wfProficiency());
    case 'PassivePerception': return 10 + wfMod('WIS') + (wfDoc.getField('PerceptionTrained').value !== 'Off' ? wfProficiency() : 0);
    case 'SpellDC': return 8 + wfProficiency() + wfMod('INT');
    case 'CharacterSummary': return wfDoc.getField('CharacterName').value + '  |  ' + wfDoc.getField('ClassName').value + '  |  Level ' + wfDoc.getField('Level').value;
    }
    return '';
}
function wfApplyPanels() {
    var panels = ['Features', 'Notes', 'Spells', 'Gear'];
    for (var i = 0; i < panels.length; i++) {
        var name = panels[i];
        var collapsed = String(wfDoc.getField(name + 'Collapsed').value) === '1';
        wfDoc.getField(name + 'Text').display = collapsed ? display.hidden : display.visible;
        wfDoc.getField(name + 'Placeholder').display = collapsed ? display.visible : display.hidden;
    }
}
function wfToggle(name) {
    var state = wfDoc.getField(name + 'Collapsed');
    state.value = String(state.value) === '1' ? '0' : '1';
    wfApplyPanels();
}
function wfMultiline(value, width) {
    var lines = value.split('\n'), output = [];
    for (var i = 0; i < lines.length; i++) {
        var line = lines[i];
        while (line.length > width) {
            var cut = line.lastIndexOf(' ', width);
            if (cut < 1) cut = width;
            output.push(line.slice(0, cut)); line = line.slice(cut).replace(/^ +/, '');
        }
        output.push(line);
    }
    return output.join('\r');
}
function wfPreset(kind) {
    var warrior = {
        CharacterName:'Arden Vale', ClassName:'Warrior', Level:3, Ancestry:'Human', Background:'Roadwarden',
        STR:16, DEX:12, CON:14, INT:10, WIS:13, CHA:8, ArmorBase:14, HPBase:8,
        AttackAbility:'Strength', Shield:'Yes', PerceptionTrained:'Yes',
        FeaturesText:'SECOND WIND\nOnce per rest, recover a little stamina.\n\nSTEADY GUARD\nHold a narrow passage so your allies can escape.',
        NotesText:'Find the missing caravan at Blackpine Bridge.\n\nCompanion: a stubborn mule named Copper.',
        SpellsText:'NO PREPARED SPELLS\nThis warrior relies on steel, planning, and a very reliable shield.\n\nThe spell DC above is still calculated, so changing INT is easy to test.',
        GearText:'Longsword\nShield\nTravel-worn scale coat\nRope, lantern, bedroll\n12 gold pieces\n\nQuest item: a sealed letter addressed to the bridge keeper.'
    };
    var mage = {
        CharacterName:'Mira Ember', ClassName:'Mage', Level:3, Ancestry:'Elf', Background:'Archive apprentice',
        STR:8, DEX:14, CON:12, INT:16, WIS:13, CHA:10, ArmorBase:10, HPBase:6,
        AttackAbility:'Intelligence', Shield:'Off', PerceptionTrained:'Off',
        FeaturesText:'ARCANE RECOVERY\nRecover a small reserve of magic during a quiet rest.\n\nSCHOLAR\nYou can usually identify a mysterious rune.',
        NotesText:'A silver moth appears whenever the old tower is near.\n\nAsk the archivist about the seventh bell.',
        SpellsText:'EMBER DART\nA small, precise bolt of fire.\n\nWARDING THREAD\nA shimmering thread warns you of approaching danger.\n\nLANTERN WISP\nA floating light follows a creature you choose.',
        GearText:'Ashwood staff\nSpellbook with a copper clasp\nInk, quills, chalk\nA bottle of starlight\n8 gold pieces\n\nQuest item: a map with a room that moves.'
    };
    var values = kind === 'mage' ? mage : warrior;
    wfDoc.calculate = false;
    for (var key in values) if (values.hasOwnProperty(key)) {
        var value = values[key];
        if (key.slice(-4) === 'Text') value = wfMultiline(value, key === 'FeaturesText' || key === 'NotesText' ? 38 : 88);
        wfDoc.getField(key).value = value;
    }
    wfDoc.calculate = true;
    wfDoc.calculateNow();
    wfApplyPanels();
    wfDoc.getField('ScriptStatus').value = 'JavaScript ready';
}
function wfReset() {
    wfDoc.resetForm();
    wfDoc.calculateNow();
    wfApplyPanels();
    wfDoc.getField('ScriptStatus').value = 'JavaScript ready';
}
function wfValidate(label, low, high) {
    var n = Number(event.value);
    if (String(event.value).replace(/\s/g, '') === '' || !isFinite(n) || Math.floor(n) !== n || n < low || n > high) {
        app.alert(label + ' must be a whole number from ' + low + ' to ' + high + '.');
        event.rc = false;
    }
}
// Opening a saved sheet recomputes derived values and restores visibility, without loading a preset.
wfApplyPanels();
wfDoc.calculateNow();
wfDoc.getField('ScriptStatus').value = 'JavaScript ready';
