From the project folder:
  
  for macos turn off sleep
  caffeinate -dimsu -t 8500
  ** Do not forget to put into DND

  cd ~/Projects/SpeechToTextMacos
  ./build_app.sh
  open build/SpeechToText.app

  ./build_app.sh compiles the app and packages it as build/SpeechToText.app, and open launches it like any normal app. You only need to rebuild after changing the code.

  Other options:
  - To see the app's log output in the terminal, run the program inside the app directly:
  ./build/SpeechToText.app/Contents/MacOS/SpeechToText
    Press Ctrl+C to quit it.
  - For a quicker build while you're making changes, ./build_app.sh debug builds a debug version instead of a release one.
  - To quit the app from the terminal, use pkill -x SpeechToText.

  Don't use swift run. It runs the program without the app wrapper, so macOS won't show the microphone permission prompt and listening won't work.

  --- RUN COMMANDS	
  caffeinate -dimsu -t 8500 & open build/SpeechToText.app
  caffeinate -dimsu open -W build/SpeechToText.app

