# convertsub
A script that will keep only wanted subtitles from a single MKV file. Call the script with a trailing file path and it will process the items in that location. By default it keeps eng, and und (undefined). You can change these in the script for your native language.

*Process*
- When processing files, the changes are written to a temp file. Upon success, the original file is removed and replaced with the updated version.
- Use of --sdh will keep SDH subs for the hearing impaired.
- Tracks get language names comments if available such as "English" as well as special tracks like Commentary, Director, etc. are standardized.
- und (undefined) tracks are kept for safety so a valid track isn't lost, however the script will also look at the Track Name comment to attempt to find a language there.  For example, if a comment contains "English Commentary" and the track is und, it will be changed to eng. If a track is still und, it'll get a Track name comment of "English (und)" since it is presumed to be English.

This script is useful to call with a tool like Tdarr for use in a flow. Your Tdarr OS will still require the below dependencies installed. If Tdarr ever includes all of the below items available to flows, I'd probably do a proper plug-in for it.

*Requirements*

1. mkvmerge
2. mkvpropedit
3. jq

*AI Disclosure*

Much of the script is written by me, however, some of the more complex items such as language formatting, detection, and parsing I needed some help with how to accomplish. AI was used to help write some of these functions with me doing code review and testing. AI did not have direct access to modify this script, I used browser chat with needed copy/pasted sections for assistance. AI also assisted with the version change summaries.
