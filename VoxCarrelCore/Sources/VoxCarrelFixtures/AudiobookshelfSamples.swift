import Foundation

/// What a real Audiobookshelf server (2.38.0, holding only made-up books) answered,
/// cut down to what is read. Kept so the reader is tried against the server's own words.
public enum AudiobookshelfSamples {
    public static let itemId = "fa3c3f33-2191-4468-b3ae-ec714f70ad10"
    public static let libraryId = "c7abe4bf-4941-48bd-9646-49914fb2e8b3"
    public static let status = #"""
{
 "app": "audiobookshelf",
 "serverVersion": "2.38.0",
 "isInit": true,
 "language": "en-us",
 "authMethods": [
  "local"
 ]
}
"""#
    public static let libraries = #"""
{
 "libraries": [
  {
   "id": "c7abe4bf-4941-48bd-9646-49914fb2e8b3",
   "name": "Books",
   "mediaType": "book"
  },
  {
   "id": "pod",
   "name": "Shows",
   "mediaType": "podcast"
  }
 ]
}
"""#
    public static let list = #"""
{
 "results": [
  {
   "id": "fa3c3f33-2191-4468-b3ae-ec714f70ad10",
   "ino": "122",
   "libraryId": "c7abe4bf-4941-48bd-9646-49914fb2e8b3",
   "isFile": false,
   "addedAt": 1796356222755,
   "updatedAt": 1796356222755,
   "isMissing": false,
   "isInvalid": false,
   "mediaType": "book",
   "media": {
    "id": "33ac9222-d1aa-42a0-a8b7-cf00809873e3",
    "metadata": {
     "title": "The Clockmaker's Apprentice",
     "titleIgnorePrefix": "Clockmaker's Apprentice, The",
     "subtitle": null,
     "authorName": "Ruth Abernathy",
     "authorNameLF": "Abernathy, Ruth",
     "narratorName": "Simon Feld",
     "seriesName": "",
     "genres": [
      "Historical Fiction"
     ],
     "publishedYear": "2021",
     "publishedDate": null,
     "publisher": null,
     "description": null,
     "isbn": null,
     "asin": null,
     "language": null,
     "explicit": false,
     "abridged": false
    },
    "coverPath": "/metadata/items/fa3c3f33-2191-4468-b3ae-ec714f70ad10/cover.jpg",
    "tags": [
     "book club"
    ],
    "numTracks": 1,
    "numAudioFiles": 1,
    "numChapters": 3,
    "duration": 2.392,
    "size": 146049,
    "ebookFormat": "epub"
   },
   "numFiles": 4,
   "size": 147104
  }
 ],
 "total": 1,
 "limit": 2,
 "page": 0,
 "sortDesc": false,
 "mediaType": "book",
 "minified": false,
 "collapseseries": false,
 "include": "",
 "offset": 0
}
"""#
    public static let item = #"""
{
 "id": "fa3c3f33-2191-4468-b3ae-ec714f70ad10",
 "ino": "122",
 "libraryId": "c7abe4bf-4941-48bd-9646-49914fb2e8b3",
 "path": "/audiobooks/Ruth Abernathy/The Clockmaker's Apprentice",
 "relPath": "Ruth Abernathy/The Clockmaker's Apprentice",
 "isFile": false,
 "addedAt": 1796356222755,
 "updatedAt": 1796356222755,
 "isMissing": false,
 "isInvalid": false,
 "mediaType": "book",
 "media": {
  "id": "33ac9222-d1aa-42a0-a8b7-cf00809873e3",
  "metadata": {
   "title": "The Clockmaker's Apprentice",
   "subtitle": null,
   "authors": [
    {
     "id": "117d59bd-0edc-4af1-b49e-25a53b5fcb8a",
     "name": "Ruth Abernathy"
    }
   ],
   "narrators": [
    "Simon Feld"
   ],
   "series": [
    {
     "id": "s1",
     "name": "The Clockwork Cycle",
     "sequence": "2"
    }
   ],
   "genres": [
    "Historical Fiction"
   ],
   "publishedYear": "2021",
   "publishedDate": null,
   "publisher": null,
   "description": null,
   "isbn": null,
   "asin": "B0TESTASIN",
   "language": null,
   "explicit": false,
   "abridged": false,
   "titleIgnorePrefix": "Clockmaker's Apprentice, The",
   "authorName": "Ruth Abernathy",
   "authorNameLF": "Abernathy, Ruth",
   "narratorName": "Simon Feld",
   "seriesName": "",
   "descriptionPlain": "An apprentice mends more than clocks."
  },
  "coverPath": "/metadata/items/fa3c3f33-2191-4468-b3ae-ec714f70ad10/cover.jpg",
  "tags": [
   "book club"
  ],
  "numTracks": 1,
  "numAudioFiles": 1,
  "numChapters": 3,
  "duration": 2.392,
  "size": 146049,
  "ebookFormat": "epub",
  "libraryItemId": "fa3c3f33-2191-4468-b3ae-ec714f70ad10",
  "audioFiles": [
   {
    "index": 2,
    "ino": "900",
    "metadata": {
     "filename": "Part 2.mp3",
     "ext": ".mp3",
     "relPath": "Part 2.mp3",
     "size": 50
    },
    "duration": 1,
    "mimeType": "audio/mpeg",
    "exclude": false
   },
   {
    "index": 1,
    "ino": "147",
    "metadata": {
     "filename": "The Clockmaker's Apprentice.m4b",
     "ext": ".m4b",
     "relPath": "The Clockmaker's Apprentice.m4b",
     "size": 112413
    },
    "duration": 2.392,
    "mimeType": "audio/mp4",
    "exclude": false
   },
   {
    "index": 3,
    "ino": "901",
    "metadata": {
     "filename": "Sample.mp3",
     "ext": ".mp3",
     "relPath": "Sample.mp3",
     "size": 5
    },
    "duration": 1,
    "mimeType": "audio/mpeg",
    "exclude": true
   }
  ],
  "ebookFile": {
   "ino": "145",
   "metadata": {
    "filename": "The Clockmaker's Apprentice.epub",
    "ext": ".epub",
    "relPath": "The Clockmaker's Apprentice.epub",
    "size": 33636
   },
   "isSupplementary": null,
   "addedAt": 1796356222519,
   "updatedAt": 1796356222519,
   "fileType": "ebook",
   "ebookFormat": "epub"
  }
 },
 "numFiles": 4,
 "size": 147104
}
"""#
    public static let me = #"""
{
 "id": "user-1",
 "username": "root",
 "type": "root",
 "mediaProgress": [
  {
   "id": "0cf8116f-2a89-4575-9d83-ff4131d384d0",
   "userId": "user-1",
   "libraryItemId": "fa3c3f33-2191-4468-b3ae-ec714f70ad10",
   "episodeId": null,
   "mediaItemId": "33ac9222-d1aa-42a0-a8b7-cf00809873e3",
   "mediaItemType": "book",
   "duration": 2.392,
   "progress": 0.5,
   "currentTime": 1.2,
   "isFinished": false,
   "hideFromContinueListening": false,
   "ebookLocation": null,
   "ebookProgress": 0,
   "lastUpdate": 1796356239734,
   "startedAt": 1796356239733,
   "finishedAt": null
  },
  {
   "libraryItemId": "podcast-item",
   "episodeId": "ep-1",
   "currentTime": 5,
   "isFinished": false,
   "startedAt": 1,
   "finishedAt": null
  },
  {
   "libraryItemId": "done-item",
   "episodeId": null,
   "currentTime": 0,
   "isFinished": true,
   "startedAt": 1796000000000,
   "finishedAt": 1796100000000
  }
 ],
 "bookmarks": [
  {
   "libraryItemId": "fa3c3f33-2191-4468-b3ae-ec714f70ad10",
   "time": 1,
   "title": "A good line",
   "createdAt": 1796356239767
  },
  {
   "libraryItemId": "fa3c3f33-2191-4468-b3ae-ec714f70ad10",
   "time": 0.5,
   "title": "Earlier",
   "createdAt": 1796356239000
  }
 ],
 "permissions": {
  "download": true,
  "update": true,
  "delete": true,
  "upload": true,
  "createEreader": true,
  "accessAllLibraries": true,
  "accessAllTags": true,
  "accessExplicitContent": true,
  "selectedTagsNotAccessible": false
 }
}
"""#
}
