import java.util.*;

public class WordCountSequential {
    public static void main(String[] args) throws Exception {
        String input = args.length > 0 ? args[0] : "input.txt";
        String output = args.length > 1 ? args[1] : "out/sequential_result.txt";
        long start = System.currentTimeMillis();
        String text = WordCountUtil.readFile(input);
        HashMap<String, Integer> freq = WordCountUtil.countWords(text);
        WordCountUtil.writeOutput(freq, output);
        long end = System.currentTimeMillis();
        System.out.println("Sequential word count finished");
        System.out.println("Input file: " + input);
        System.out.println("Output file: " + output);
        System.out.println("Unique words: " + freq.size());
        System.out.println("Execution time ms: " + (end - start));
    }
}
