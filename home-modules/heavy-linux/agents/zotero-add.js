// Adds items to Zotero the way "Add Item by Identifier" does. Select the
// target collection, then paste this into Tools -> Developer -> Run
// JavaScript and run it.

// arXiv IDs without a version, e.g. '2412.20292'
const arxiv = [];
// DOI -> PDF in `pdfDir` to attach, or null to let Zotero look for an
// open-access PDF
const dois = {};
const pdfDir = '';

const libraryID = ZoteroPane.getSelectedLibraryIDs()[0];
const selected = ZoteroPane.getSelectedCollections().map(c => c.id);
const collections = selected.length ? selected : false;

const lookup = async (identifier, saveAttachments) => {
	const translate = new Zotero.Translate.Search();
	translate.setIdentifier(identifier);
	translate.setTranslator(await translate.getTranslators());
	const items = await translate.translate({ libraryID, collections, saveAttachments });
	if (!items.length) throw new Error('nothing found');
	return items[0];
};

const failed = [];
for (const id of arxiv) {
	await lookup({ arXiv: id }, true).catch(e => failed.push(`${id}: ${e}`));
	await new Promise(resolve => setTimeout(resolve, 3000)); // arXiv API rate limit
}
for (const [doi, pdf] of Object.entries(dois)) {
	try {
		const item = await lookup({ DOI: doi }, !pdf);
		if (pdf) {
			await Zotero.Attachments.importFromFile({
				file: `${pdfDir}/${pdf}`,
				parentItemID: item.id,
				fileBaseName: Zotero.Attachments.getFileBaseNameFromItem(item),
			});
		}
	}
	catch (e) {
		failed.push(`${doi}: ${e}`);
	}
}
return failed.length ? `failed:\n${failed.join('\n')}` : 'all added';
