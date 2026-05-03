import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.regex.*;

public class WordCountUtil implements Serializable {
    private static final long serialVersionUID = 1L;
    private static final Pattern WORD_PATTERN = Pattern.compile("\\b[^\\W_']+(?:'[^\\W_']+)*\\b", Pattern.UNICODE_CHARACTER_CLASS);

    public static String readFile(String path) throws IOException {
        return new String(Files.readAllBytes(Paths.get(path)), StandardCharsets.UTF_8);
    }

    public static void writeOutput(Map<String, Integer> freq, String path) throws IOException {
        ArrayList<String> keys = new ArrayList<String>(freq.keySet());
        Collections.sort(keys);
        BufferedWriter writer = Files.newBufferedWriter(Paths.get(path), StandardCharsets.UTF_8);
        try {
            for (String key : keys) {
                writer.write(key + ": " + freq.get(key));
                writer.newLine();
            }
        } finally {
            writer.close();
        }
    }

    public static ArrayList<String> splitByWords(String text, int nParts) {
        ArrayList<String> result = new ArrayList<String>();
        if (nParts <= 0) nParts = 1;
        String[] words = text.trim().isEmpty() ? new String[0] : text.trim().split("\\s+");
        if (words.length == 0) {
            for (int i = 0; i < nParts; i++) result.add("");
            return result;
        }
        int base = words.length / nParts;
        int extra = words.length % nParts;
        int pos = 0;
        for (int i = 0; i < nParts; i++) {
            int size = base + (i < extra ? 1 : 0);
            StringBuilder sb = new StringBuilder();
            for (int j = 0; j < size && pos < words.length; j++, pos++) {
                if (sb.length() > 0) sb.append(' ');
                sb.append(words[pos]);
            }
            result.add(sb.toString());
        }
        return result;
    }

    public static HashMap<String, Integer> countWords(String text) {
        HashMap<String, Integer> freq = new HashMap<String, Integer>();
        Matcher matcher = WORD_PATTERN.matcher(text.toLowerCase(Locale.ROOT));
        while (matcher.find()) {
            String word = matcher.group();
            Integer old = freq.get(word);
            freq.put(word, old == null ? 1 : old + 1);
        }
        return freq;
    }

    public static HashMap<String, Integer> merge(List<HashMap<String, Integer>> parts) {
        HashMap<String, Integer> total = new HashMap<String, Integer>();
        for (HashMap<String, Integer> part : parts) {
            for (Map.Entry<String, Integer> e : part.entrySet()) {
                Integer old = total.get(e.getKey());
                total.put(e.getKey(), old == null ? e.getValue() : old + e.getValue());
            }
        }
        return total;
    }
}
