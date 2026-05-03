import java.util.*;
import parcs.*;

public class WordCountWorker implements AM {
    public void run(AMInfo info) {
        String textChunk = (String) info.parent.readObject();
        HashMap<String, Integer> localFreq = WordCountUtil.countWords(textChunk);
        info.parent.write(localFreq);
    }
}
